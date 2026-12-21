// SPDX-License-Identifier: MIT
import Darwin

// Roland SC-88Pro, pp. 70, 180, 184 and 198. The stored patch uses
// rate-independent parameter units, including delay and gate times.
struct GSInsertionSettings: Equatable {
    static let gate: UInt16 = 0x0156
    var parts: UInt32 = 0
    var program: UInt16 = 0
    var parameters = SIMD32<UInt8>()

    init() {
        parameters[0x17] = 40
        parameters[0x1f] = 1
    }

    mutating func select(_ code: UInt16, _ spec: GSProgram) {
        // Keep controller routing, sends and part assignments across types.
        for i in 3...0x16 { parameters[i] = spec.initial[i] }
        program = spec.supported ? code : 0
    }

    // Two reserved bytes hold the latest received controller samples.
    // Encode bipolar center as zero so the original snapshot slots stay
    // zero in patches with no controller assignments.
    mutating func set(_ address: Int, _ raw: Int) -> Bool {
        let depth = address == 0x1c || address == 0x1e
        let value = UInt8(depth ? raw ^ 64 : raw)
        if parameters[address] == value { return false }
        parameters[address] = value
        if address == 0x1b || address == 0x1d { parameters[(address - 0x1b) / 2] = 0 }
        return true
    }

    func active(_ spec: GSProgram) -> SIMD32<UInt8> {
        var result = parameters
        spec.apply(&result, spec.first, slot: 0)
        spec.apply(&result, spec.second, slot: 1)
        return result
    }

    // Pre Delay Time table, in tenths of a millisecond.
    var preDelay: Int { gsPreDelay(parameters[4]) }
}

// First-order digital shelving filter. The pole and zero are symmetric
// about the corner frequency in the prewarped analog domain.
private struct Shelf {
    private var b0: Float = 1, b1: Float = 0, pole: Float = 0
    private var state = SIMD2<Float>.zero

    mutating func clear() { state = .zero }

    mutating func set(_ dB: Int, corner: Double, high: Bool) {
        if dB == 0 { self = Shelf(); return }
        let root = exp2(Double(dB) / 12.041199826559248)
        let k = high ? corner * root : corner / root
        let lo = high ? k : corner * root
        let hi = high ? root * root : 1
        b0 = Float((lo + hi) / (1 + k))
        b1 = Float((lo - hi) / (1 + k))
        pole = Float((1 - k) / (1 + k))
    }

    @inline(__always)
    mutating func process(_ x: SIMD2<Float>) -> SIMD2<Float> {
        let y = state + x * b0
        state = x * b1 + y * pole
        return y
    }
}

// A sparse, finite stereo impulse response. Each time stratum contributes
// one reflection, with decorrelated polarity on each side. This keeps the
// gate finite even for reverse and sweeping envelopes. It uses no feedback.
private struct Reflection {
    var frames = 0
    var gain = SIMD2<Float>.zero
}

struct GSInsertion {
    private let history: UnsafeMutableBufferPointer<SIMD2<Float>>
    private let taps: UnsafeMutableBufferPointer<Reflection>
    private let rate, lowCorner, highCorner: Double
    private var low = Shelf(), high = Shelf()
    private var position = 0, filled = 0, tail = 0, lifetime = 0
    private var dry: Float = 1, wet: Float = 0, level: Float = 1
    private var sends = SIMD3<Float>.zero
    private var spec = GSProgram(0)
    private let dsp: UnsafeMutablePointer<GSProcessor>
    private(set) var settings = GSInsertionSettings()

    init(rate: Double, history: UnsafeMutableBufferPointer<SIMD2<Float>>, corners: FilterCorners,
         curves: XGCurves, storage: Storage) throws {
        dsp = try storage.make(1) { try GSProcessor(rate, corners, curves, history, storage) }
        self.rate = rate
        self.history = history
        taps = try storage.buffer(repeating: Reflection(), count: 32)
        // Fixed approximate shelf corners. Stay below Nyquist at low rates.
        lowCorner = tan(Double.pi * 100 / rate)
        highCorner = tan(Double.pi * min(8000 / rate, 0.4))
    }

    var mask: UInt32 { settings.program == 0 ? 0 : settings.parts }
    var pitchMask: UInt32 {
        switch settings.program {
        case 0x0160, 0x0161, 0x0500: return settings.parts
        default: return 0
        }
    }
    private var generatesNoise: Bool {
        settings.program == 0x0173 && settings.parts != 0 && dsp.pointee.generatesNoise
    }
    var hasTail: Bool { tail > 0 || generatesNoise }
    var mono: Bool { spec.mono && (settings.program != 0x0173 || settings.parameters[0x11] == 0) }
    var controlled: Bool { settings.parameters[0x1b] != 0 || settings.parameters[0x1d] != 0 }

    mutating func clear() {
        // No need to zero delay memory in a MIDI callback.
        position = 0
        filled = 0
        tail = 0
        low.clear()
        high.clear()
        dsp.pointee.clear()
    }

    mutating func restore(_ image: GSInsertionSettings) {
        clear()
        settings = image
        spec = GSProgram(image.program)
        if image.program == GSInsertionSettings.gate { configureReflections() }
        configure(reset: true)
    }

    mutating func assign(_ part: Int, _ value: Int) {
        if value == 1 { settings.parts |= 1 << part }
        if value == 0 { settings.parts &= ~(1 << part) }
    }

    mutating func receive(_ address: Int, _ data: Payload, dual: Bool, users: borrowing GSUserEffects) {
        if address == 0 && data.count == 2 {
            let code = UInt16(data[0] << 8 | data[1])
            if data[0] == 0x40, data[1] < 64, let source = users[data[1]].code {
                let patch = users[data[1]]
                settings.select(source, GSProgram(source))
                for i in 3...0x16 where patch.bytes[i] != 128 { settings.parameters[i] = patch.bytes[i] }
            } else {
                settings.select(code, GSProgram(code))
            }
            restore(settings)
            return
        }
        if data.count != 1 || !spec.valid(address, data[0]) { return }
        if dual && (address == 0x19 || address == 0x1f) { return }
        if !settings.set(address, data[0]) { return }
        if settings.program == GSInsertionSettings.gate && address <= 5 { configureReflections() }
        configure(reset: false)
    }

    mutating func control(_ part: Int, _ source: Int, _ raw: Int) {
        guard mask & (1 << part) != 0 && source != 0 else { return }
        var changed = false
        for slot in 0..<2 where settings.parameters[0x1b + 2 * slot] == source {
            let value = UInt8(source == 0x61 ? (raw >> 7) ^ 64 : raw)
            if settings.parameters[slot] != value {
                settings.parameters[slot] = value
                changed = true
            }
        }
        if changed { configure(reset: false) }
    }

    mutating func resetControls(_ part: Int, _ ch: UnsafePointer<Channel>) {
        for slot in 0..<2 {
            let source = Int(settings.parameters[0x1b + slot * 2])
            if source == 0 { continue }
            let value = source == 0x60 ? ch.pointee.aftertouch :
                source == 0x61 ? ch.pointee.bend : ch.pointee.cc[source]
            control(part, source, value)
        }
    }

    private mutating func configure(reset: Bool) {
        if settings.program == 0 { return }
        let p = settings.active(spec)
        sends = SIMD3(Float(p[0x17]), Float(p[0x18]), Float(p[0x19])) / 127
        if settings.program != GSInsertionSettings.gate {
            dsp.pointee.configure(settings.program, p, mono: mono, reset: reset)
            return
        }
        let balance = Float(p[0x12]) / 127
        dry = 1 - balance
        wet = balance * 0.5
        low.set(Int(p[0x13]) - 64, corner: lowCorner, high: false)
        high.set(Int(p[0x14]) - 64, corner: highCorner, high: true)
        level = Float(p[0x16]) / 127
    }

    private mutating func configureReflections() {
        let p = settings.parameters
        let delay = Int((rate * Double(settings.preDelay) / 10000).rounded())
        let width = max(1, Int((rate * Double(Int(p[5]) + 1) / 200).rounded()))
        lifetime = delay + width + Int(rate * 0.08)
        var random: UInt32 = 0x48ab17d9
        let scale = Float(1 / sqrt(Double(taps.count)))
        for i in taps.indices {
            random = random &* 1664525 &+ 1013904223
            let jitter = Float(random >> 16) / 65536
            let t = i == 0 ? 0 : (Float(i) + jitter) / Float(taps.count)
            let phase = SIMD2<Float>(random & 0x1000 == 0 ? 1 : -1, random & 0x8000 == 0 ? 1 : -1)
            let envelope: SIMD2<Float>
            switch p[3] {
            case 1: envelope = .init(repeating: 1.73 * t)
            case 2: envelope = .init(1.73 * t, 1.73 * (1 - t))
            case 3: envelope = .init(1.73 * (1 - t), 1.73 * t)
            default: envelope = .init(repeating: 1)
            }
            taps[i] = Reflection(frames: delay + min(width - 1, Int(t * Float(width))),
                                 gain: phase * envelope * scale)
        }
    }

    // Eight frames share the offsets and gains. Each lane still sums the
    // taps in source order. The sparse response has no feedback, so the
    // entire group can enter the history before reading a zero-delay tap.
    @inline(__always)
    private func reflections8() -> SIMD16<Float> {
        let size = history.count
        let samples = history.baseAddress!
        var result = SIMD16<Float>.zero
        for k in taps.indices {
            let tap = taps[k]
            let start = position - tap.frames
            let index = start < 0 ? start + size : start
            var eight: SIMD16<Float>
            if index <= size - 8 {
                eight = UnsafeRawPointer(samples + index).loadUnaligned(as: SIMD16<Float>.self)
            } else {
                // A window that crosses the ring boundary has two spans.
                eight = .zero
                var p = index
                for i in 0..<8 {
                    eight[i * 2] = samples[p].x
                    eight[i * 2 + 1] = samples[p].y
                    p += 1
                    if p == size { p = 0 }
                }
            }
            let gain = SIMD4<Float>(lowHalf: tap.gain, highHalf: tap.gain)
            let pair = SIMD8<Float>(lowHalf: gain, highHalf: gain)
            result += eight * SIMD16(lowHalf: pair, highHalf: pair)
        }
        return result
    }

    @inline(__always)
    private mutating func returnGate(_ mix: Mix, _ i: Int, _ left: UnsafeMutablePointer<Float>,
                                     _ right: UnsafeMutablePointer<Float>, _ reflections: SIMD2<Float>) {
        let signal = SIMD2(mix.insertL[i], mix.insertR[i])
        let filtered = high.process(low.process(signal * dry + reflections * wet)) * level
        left[i] += filtered.x
        right[i] += filtered.y
        let send = sends * ((filtered.x + filtered.y) * 0.70710677)
        mix.room[i] += send.x
        mix.chorus[i] += send.y
        mix.delay[i] += send.z
    }

    mutating func process(_ mix: Mix, _ frames: Int, equalize: Bool, bands: SIMD4<UInt8>) {
        let useEQ = equalize && settings.parameters[0x1f] == 1
        if settings.program != GSInsertionSettings.gate {
            processPatch(mix, frames, useEQ, bands)
            return
        }
        let left = useEQ ? mix.eqL : mix.left, right = useEQ ? mix.eqR : mix.right
        let size = history.count
        let last = taps[taps.count - 1].frames
        var i = 0
        while i < frames {
            // Leave partial groups, onset, tail retirement and the write
            // wrap to the single-frame path. Never read beyond this call.
            if frames - i >= 8, tail > 8, filled >= last, position <= size - 8, last <= size - 8 {
                for j in 0..<8 {
                    let pair = SIMD2(mix.insertL[i + j], mix.insertR[i + j])
                    if pair != .zero { tail = lifetime }
                    history[position + j] = .init(repeating: (pair.x + pair.y) * 0.5)
                    tail -= 1
                }
                let reflected = reflections8()
                for j in 0..<8 {
                    let tap = SIMD2(reflected[j * 2], reflected[j * 2 + 1])
                    returnGate(mix, i + j, left, right, tap)
                }
                filled = min(filled + 8, size - 1)
                position += 8
                if position == size { position = 0 }
                i += 8
                continue
            }
            let signal = SIMD2(mix.insertL[i], mix.insertR[i])
            if signal != .zero { tail = lifetime }
            if tail == 0 { i += 1; continue }
            // Preserve the dry stereo image. Both channels excite the room.
            history[position] = .init(repeating: (signal.x + signal.y) * 0.5)
            var reflections = SIMD2<Float>.zero
            for k in taps.indices {
                let tap = taps[k]
                if tap.frames > filled { break }
                let read = position - tap.frames
                reflections += history[read < 0 ? read + size : read] * tap.gain
            }
            returnGate(mix, i, left, right, reflections)
            i += 1
            if filled < size - 1 { filled += 1 }
            position += 1
            if position == size { position = 0 }
            tail -= 1
            if tail == 0 { clear() }
        }
    }
}

extension GSInsertion {
    func advance(_ frames: Int) {
        if settings.program != 0 && settings.program != GSInsertionSettings.gate {
            dsp.pointee.advance(frames)
        }
    }

    private mutating func processPatch(_ mix: Mix, _ frames: Int, _ useEQ: Bool, _ bands: SIMD4<UInt8>) {
        let generate = generatesNoise
        let pitch = pitchMask != 0
        let mono = self.mono
        dsp.pointee.postEQ(mono && useEQ ? bands : .init(0, 64, 0, 64))
        let left = useEQ ? mix.eqL : mix.left, right = useEQ ? mix.eqR : mix.right
        for i in 0..<frames {
            let pair = SIMD2(mix.insertL[i], mix.insertR[i])
            if pair != .zero || generate { tail = 128 }
            if tail == 0 {
                dsp.pointee.advance(1)
                continue
            }
            let output = dsp.pointee.process(pair, generate: generate, attack: pitch ? mix.attack[i] : .zero)
            let send = sends * ((output.x + output.y) * 0.70710677)
            mix.room[i] += send.x
            mix.chorus[i] += send.y
            mix.delay[i] += send.z
            if mono {
                // The original part pan is ignored for mono programs.
                // Reuse the consumed insert planes for an independent return
                // so master pan still acts on all other sounding parts.
                let y = dsp.pointee.returnEQ(output)
                mix.insertL[i] = y.x
                mix.insertR[i] = y.y
            } else {
                left[i] += output.x
                right[i] += output.y
            }
            tail -= 1
            if tail == 0 {
                if dsp.pointee.drained { dsp.pointee.clear() }
                else { tail = 128 }
            }
        }
    }
}
