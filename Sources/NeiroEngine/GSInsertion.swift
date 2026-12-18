// SPDX-License-Identifier: MIT
import Darwin

// Roland SC-88Pro, pp. 70, 180, 184 and 198. DT1 fields are kept as
// received so restoring a patch at a different sample rate is lossless.
struct GSInsertionSettings: Equatable {
    static let gate: UInt16 = 0x0156
    var parts: UInt32 = 0
    var program: UInt16 = 0
    var parameters = SIMD32<UInt8>()

    init() {
        parameters[0x17] = 40
        parameters[0x1f] = 1
    }

    mutating func select(_ code: UInt16) {
        // Keep the post-effect sends and part assignments across programs.
        for i in 3...0x16 { parameters[i] = 0 }
        program = code == Self.gate ? code : 0
        if program == Self.gate {
            parameters[4] = 5
            parameters[5] = 12
            parameters[0x12] = 41
            parameters[0x13] = 64
            parameters[0x14] = 61
            parameters[0x16] = 112
        }
    }

    func valid(_ address: Int, _ value: Int) -> Bool {
        switch address {
        case 0x17...0x19: return value <= 127
        case 0x1f: return value <= 1
        default: break
        }
        guard program == Self.gate else { return false }
        switch address {
        case 3: return value <= 3
        case 4, 0x12, 0x16: return value <= 127
        case 5: return value <= 99
        case 0x13, 0x14: return (52...76).contains(value)
        default: return false
        }
    }

    // Pre Delay Time table, in tenths of a millisecond.
    var preDelay: Int {
        let v = Int(parameters[4])
        switch v {
        case ...50: return v
        case ...60: return 50 + 5 * (v - 50)
        case ...100: return 100 + 10 * (v - 60)
        default: return min(1000, 500 + 20 * (v - 100))
        }
    }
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
    private(set) var settings = GSInsertionSettings()

    init(rate: Double, history: UnsafeMutableBufferPointer<SIMD2<Float>>, storage: Storage) throws {
        self.rate = rate
        self.history = history
        taps = try storage.buffer(repeating: Reflection(), count: 32)
        // Fixed approximate shelf corners. Stay below Nyquist at low rates.
        lowCorner = tan(Double.pi * 100 / rate)
        highCorner = tan(Double.pi * min(8000 / rate, 0.4))
    }

    var mask: UInt32 { settings.program == 0 ? 0 : settings.parts }
    var hasTail: Bool { tail > 0 }

    mutating func clear() {
        // No need to zero delay memory in a MIDI callback.
        position = 0
        filled = 0
        tail = 0
        low.clear()
        high.clear()
    }

    mutating func restore(_ image: GSInsertionSettings) {
        clear()
        settings = image
        if image.program == GSInsertionSettings.gate {
            configureReflections()
            configureLevels()
        }
    }

    mutating func assign(_ part: Int, _ value: Int) {
        if value == 1 { settings.parts |= 1 << part }
        if value == 0 { settings.parts &= ~(1 << part) }
    }

    mutating func receive(_ address: Int, _ data: Payload, dual: Bool) {
        if address == 0 && data.count == 2 {
            settings.select(UInt16(data[0] << 8 | data[1]))
            restore(settings)
            return
        }
        if data.count != 1 || !settings.valid(address, data[0]) { return }
        if dual && (address == 0x19 || address == 0x1f) { return }
        if settings.parameters[address] == data[0] { return }
        settings.parameters[address] = UInt8(data[0])
        if settings.program == GSInsertionSettings.gate {
            if address <= 5 { configureReflections() }
            else { configureLevels() }
        }
    }

    private mutating func configureLevels() {
        let p = settings.parameters
        let balance = Float(p[0x12]) / 127
        dry = 1 - balance
        wet = balance * 0.5
        low.set(Int(p[0x13]) - 64, corner: lowCorner, high: false)
        high.set(Int(p[0x14]) - 64, corner: highCorner, high: true)
        level = Float(p[0x16]) / 127
        sends = SIMD3(Float(p[0x17]), Float(p[0x18]), Float(p[0x19])) / 127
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

    mutating func process(_ mix: Mix, _ frames: Int, equalize: Bool) {
        let useEQ = equalize && settings.parameters[0x1f] == 1
        let left = useEQ ? mix.eqL : mix.left, right = useEQ ? mix.eqR : mix.right
        let size = history.count
        for i in 0..<frames {
            let signal = SIMD2(mix.insertL[i], mix.insertR[i])
            if signal != .zero { tail = lifetime }
            if tail == 0 { continue }
            // Preserve the dry stereo image. Both channels excite the room.
            history[position] = .init(repeating: (signal.x + signal.y) * 0.5)
            var reflections = SIMD2<Float>.zero
            for k in taps.indices {
                let tap = taps[k]
                if tap.frames > filled { break }
                let read = position - tap.frames
                reflections += history[read < 0 ? read + size : read] * tap.gain
            }
            let filtered = high.process(low.process(signal * dry + reflections * wet)) * level
            left[i] += filtered.x
            right[i] += filtered.y
            let send = sends * ((filtered.x + filtered.y) * 0.70710677)
            mix.room[i] += send.x
            mix.chorus[i] += send.y
            mix.delay[i] += send.z
            if filled < size - 1 { filled += 1 }
            position += 1
            if position == size { position = 0 }
            tail -= 1
            if tail == 0 { clear() }
        }
    }
}
