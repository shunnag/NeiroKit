// SPDX-License-Identifier: MIT
import Darwin

// XG 1.26, pp. 27–28. The extended rooms include geometry in P6...9.
// These are the device parameters. The reflection model below is our own.
extension XGProgram {
    var room: Bool { (1...4).contains(msb) || (0x10...0x13).contains(msb) }
    var space: Bool { room || (9...11).contains(msb) || msb == 0x14 }

    mutating func selectSpace() {
        if room {
            // T60, initial delay, high and low cuts, predelay, density,
            // early-to-late balance and high damping.
            let c: SIMD8<UInt16>
            switch (msb, lsb) {
            case (1, 0): c = .init(18, 8, 13, 49, 0, 4, 50, 8)
            case (1, _): c = .init(25, 28, 6, 46, 13, 3, 74, 7)
            case (2, 0): c = .init(5, 16, 4, 49, 5, 3, 64, 8)
            case (2, 1): c = .init(12, 5, 4, 38, 0, 4, 50, 8)
            case (2, _): c = .init(9, 47, 5, 36, 0, 4, 60, 8)
            case (3, 0): c = .init(19, 16, 7, 54, 0, 3, 64, 6)
            case (3, _): c = .init(11, 16, 7, 51, 2, 2, 64, 6)
            case (4, _): c = .init(25, 6, 8, 49, 2, 3, 64, 5)
            case (0x10, _): c = .init(9, 11, 0, 46, 34, 4, 64, 7)
            case (0x11, _): c = .init(48, 19, 0, 44, 20, 4, 64, 7)
            case (0x12, _): c = .init(59, 63, 0, 45, 25, 4, 64, 4)
            default: c = .init(3, 3, 0, 34, 32, 4, 64, 8)
            }
            let box: SIMD4<UInt16>
            switch msb {
            case 0x10: box = .init(30, 50, 70, 7)
            case 0x11: box = .init(33, 52, 70, 16)
            case 0x12: box = .init(34, 62, 91, 13)
            case 0x13: box = .init(26, 29, 59, 15)
            default: box = .zero
            }
            let diffusion: UInt16 = msb < 16 ? 10 : (msb == 16 ? 5 : 6)
            values = SIMD16(c[0], diffusion, c[1], c[2], c[3], box.x, box.y, box.z, box.w,
                            40, c[4], c[5], c[6], c[7], 64, 0)
        } else if msb == 0x14 {
            let values3: SIMD4<UInt16> = lsb == 0 ? .init(63, 97, 0, 48)
                : (lsb == 1 ? .init(55, 105, 0, 50) : .init(43, 110, 14, 53))
            values = SIMD16(values3.x, values3.y, values3.z, values3.w, 0, 0, 0, 0, 0, 64, 0, 0, 0, 0, 0, 0)
        } else {
            switch msb {
            case 9 where lsb == 0: values = SIMD16(0, 19, 5, 16, 64, 0, 46, 0, 0, 32, 5, 0, 10, 0, 0, 0)
            case 9: values = SIMD16(2, 7, 10, 16, 64, 3, 46, 0, 0, 32, 5, 2, 10, 0, 0, 0)
            case 10: values = SIMD16(0, 15, 6, 2, 64, 0, 44, 0, 0, 32, 4, 3, 10, 0, 0, 0)
            default: values = SIMD16(1, 19, 8, 3, 64, 0, 47, 0, 0, 32, 6, 3, 10, 0, 0, 0)
            }
        }
    }

    func acceptsSpace(_ id: Int, _ v: Int) -> Bool {
        if id == 10 { return (1...127).contains(v) }
        if msb == 0x14 {
            switch id {
            case 1: return v <= 127
            case 2: return (1...127).contains(v)
            case 3: return v <= 52
            case 4: return (34...60).contains(v)
            default: return false
            }
        }
        if room {
            switch id {
            case 1: return v <= 69
            case 2: return v <= 10
            case 3, 11: return v <= 63
            case 4: return v <= 52
            case 5: return (34...60).contains(v)
            case 6: return msb >= 16 && v <= 37
            case 7: return msb >= 16 && v <= 73
            case 8: return msb >= 16 && v <= 104
            case 9: return msb >= 16 && v <= 30
            case 12: return v <= 4
            case 13, 15: return (1...127).contains(v)
            case 14: return (1...10).contains(v)
            default: return false
            }
        }
        switch id {
        case 1: return v <= (msb == 9 ? 5 : 1)
        case 2: return v <= 44
        case 3, 11: return v <= 10
        case 4: return v <= (msb == 9 ? 63 : 127)
        case 5: return (1...127).contains(v)
        case 6: return v <= 52
        case 7: return (34...60).contains(v)
        case 12: return v <= 3
        case 13: return (1...10).contains(v)
        default: return false
        }
    }
}

private struct ReflectionTap {
    var frames = 1
    var gain = SIMD2<Float>.zero
}

// Four stereo lines form eight coupled feedback paths. Read each pair
// before overwriting it. A reset only invalidates past samples. It never
// needs to clear hundreds of milliseconds of delay storage in a callback.
private struct RoomPair {
    var offset = 0, frames = 0, position = 0
    var damping = SIMD2<Float>.zero
    var decay: Float = 0

    mutating func configure(_ offset: Int, _ count: Int, _ time: Double, _ rate: Double) {
        if frames != count { clear() }
        self.offset = offset
        frames = count
        // Each round trip consumes 60 dB * length / T60.
        decay = Float(exp2(-9.965784284662087 * Double(count) / (rate * time)))
    }

    mutating func clear() {
        damping = .zero
        position = 0
    }

    @inline(__always)
    mutating func read(_ memory: UnsafeMutablePointer<SIMD2<Float>>, _ valid: Int,
                       _ high: Float) -> SIMD2<Float> {
        let x: SIMD2<Float> = valid < frames ? .zero : memory[offset &+ position]
        damping += (x - damping) * high
        return damping * decay
    }

    @inline(__always)
    mutating func write(_ memory: UnsafeMutablePointer<SIMD2<Float>>, _ value: SIMD2<Float>) {
        memory[offset &+ position] = value
        position &+= 1
        if position == frames { position = 0 }
    }
}

// Space, gated and karaoke programs are mutually exclusive with the
// other effects in a slot. Reserve the front of the slot's ring for ER
// and pre-delay. The late field uses the rest for its four line pairs.
struct XGSpace {
    private let memory: UnsafeMutablePointer<SIMD2<Float>>
    private let taps: UnsafeMutablePointer<ReflectionTap>
    private let rate: Double
    private let span, capacity: Int
    private var a = RoomPair(), b = RoomPair(), c = RoomPair(), d = RoomPair()
    private var hp = StereoSection(), lp = StereoSection(), cutLow = false, cutHigh = false
    private var count = 0, pos = 0, filled = 0, lifetime = 0, tail = 0, silent = 0
    private var first = 0, late = 0, repeatTime = 0
    private var feedback: Float = 0, high: Float = 0, earlyLevel: Float = 0, lateLevel: Float = 0
    private var damping = SIMD2<Float>.zero
    private var ambience = false, echo = false

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>, _ storage: Storage) throws {
        self.rate = rate
        memory = history.baseAddress!
        taps = try storage.buffer(repeating: ReflectionTap(), count: 20).baseAddress!
        span = min(history.count / 8, Int(rate * 0.055) + 2)
        capacity = history.count - 4 * span
    }

    var hasTail: Bool { tail != 0 }

    mutating func clear() {
        tail = 0
        pos = 0
        filled = 0
        silent = 0
        damping = .zero
        hp.clear()
        lp.clear()
        a.clear()
        b.clear()
        c.clear()
        d.clear()
    }

    // Reverb time is piecewise linear in system parameter 1.
    private func seconds(_ code: Int) -> Double {
        switch code {
        case 0...47: Double(code + 3) / 10
        case 48...57: 5 + Double(code - 47) * 0.5
        case 58...67: 10 + Double(code - 57)
        default: 20 + Double(code - 67) * 5
        }
    }

    private func frames(_ ms: Double) -> Int { max(1, min(capacity - 1, Int((ms * rate * 0.001).rounded()))) }

    private func shortDelay(_ code: Int) -> Int {
        frames((1 + (Double(code) * (1999.0 / 127)).rounded()) * 0.1)
    }

    mutating func configure(_ p: XGProgram, _ corners: FilterCorners, dedicated: Bool,
                            previous: XGProgram? = nil) {
        // Keep the early and late field for live decay, damping, balance
        // and mix edits. Changing the line lengths invalidates their reads.
        let geometryChanged = p.room && previous.map {
            p[6] != $0[6] || p[7] != $0[7] || p[8] != $0[8] || p[9] != $0[9] || p[12] != $0[12]
        } == true
        if previous == nil || geometryChanged { clear() }
        ambience = p.room
        echo = p.msb == 0x14
        let pass = echo ? 3 : (ambience ? 4 : 6)
        cutLow = p[pass] > 0
        cutHigh = p[pass + 1] < 60
        if cutLow && previous?[pass] != p[pass] { hp = StereoSection(.highPass, corner: corners[p[pass]]) }
        if cutHigh && previous?[pass + 1] != p[pass + 1] {
            lp = StereoSection(.lowPass, corner: corners[p[pass + 1]])
        }
        feedback = Float(p[echo ? 2 : (ambience ? 15 : 5)] - 64) / 68
        if echo {
            repeatTime = frames(xgDelayMS(p[1]))
            lifetime = repeatTime + Int(rate)
            extendTail()
            return
        }
        first = shortDelay(p[ambience ? 3 : 4])
        let diffusion = p[ambience ? 2 : 3]
        let density = dedicated ? min(2, p[12]) : p[12]
        let duration: Double
        let response: Double
        let color: Double
        if ambience {
            let decay = seconds(p[1])
            late = first + shortDelay(p[11])
            let geometry = Double(p[6] + p[7] + p[8])
            let scale: Double
            switch p.msb {
            case 1: scale = p.lsb == 0 ? 1 : 1.10
            case 2: scale = 0.56 + Double(p.lsb) * 0.08
            case 3: scale = 0.86
            case 4: scale = 0.67
            default: scale = min(1.12, 0.46 + geometry * 0.0036)
            }
            let balance = p[13]
            earlyLevel = min(1, Float(127 - balance) / 63) * 0.48
            lateLevel = min(1, Float(balance - 1) / 63) * 0.51
            high = Float(p[14]) * 0.1
            let length = scale * (1.1 - 0.025 * Double(density))
            let variation = Double(p[9]) * 0.00012
            func size(_ interval: Double) -> Int {
                max(7, min(span, Int((rate * interval * length).rounded()) | 1))
            }
            a.configure(capacity, size(0.02173 + variation), decay, rate)
            b.configure(capacity + span, size(0.02839 - variation), decay, rate)
            c.configure(capacity + 2 * span, size(0.03497 + variation), decay, rate)
            d.configure(capacity + 3 * span, size(0.04307 - variation), decay, rate)
            duration = (p.msb == 4 ? 23 : 48) * scale
            response = 0.32
            color = Double(p[6] - p[7] + p[8]) * 0.003
            lifetime = late + Int(rate * min(60, max(1.5, decay * 1.9)))
        } else {
            let scale = 0.1 + Double(p[2]) * (6.9 / 44)
            let scaleOfType = SIMD8<Double>(0.6, 1.18, 0.93, 1, 0.8, 0.68, 0, 0)
            duration = (p.msb == 9 ? scaleOfType[p[1]] : 1.08) * (11 + 31 * scale)
            earlyLevel = 0.8
            lateLevel = 0
            high = Float(p[13]) * 0.1
            response = Double(p[11]) * 0.1
            color = Double(p[1]) * 0.16
            lifetime = Int(rate * 1.25)
        }
        let reverse = p.msb == 11 || (p.msb == 9 && p[1] == 3)
        count = ambience ? 3 + density : 7 + 4 * density
        let norm = Float(1.25 / sqrt(Double(count)))
        let spread = Double(diffusion) / 10
        for i in 0..<count {
            let t = Double(i) / Double(count - 1)
            let jitter = 0.28 * sin(37 * t + color * 7)
            let dt = t + t * (1 - t) * jitter * spread
            let fraction = p.msb == 9 && p[1] == 5 ? dt * dt : dt
            let offset = min(capacity - 1, first + Int(rate * 0.001 * duration * fraction))
            let pan = Float(sin(7.43 * Double(i) + color) * (0.25 + 0.72 * spread))
            let contour = reverse ? t : 1 - t
            let level = Float(response * 0.42 + (1 - response * 0.42) * contour)
            let gain = (i & 2 == 0 ? norm : -norm) * level
            taps[i] = ReflectionTap(frames: offset, gain: SIMD2(sqrt(1 - pan), sqrt(1 + pan)) * gain)
        }
        repeatTime = taps[count - 1].frames
        extendTail()
    }

    private mutating func extendTail() {
        // Allow feedback to fall by at least 160 dB before truncating.
        // At the longest Karaoke repeat the maximum can exceed 90 s.
        if feedback != 0 {
            lifetime += Int(-26.575424759 * Double(repeatTime) / log2(Double(abs(feedback))))
        }
        if tail != 0 { tail = lifetime }
    }

    @inline(__always)
    private func read(_ delay: Int) -> Float {
        if delay > filled { return 0 }
        return memory[slot(delay)].x
    }

    @inline(__always)
    private func slot(_ delay: Int) -> Int {
        // 0 <= pos < capacity, 1 <= delay < capacity.
        let index = pos &- delay
        return index < 0 ? index &+ capacity : index
    }

    @inline(__always)
    private func reflect(_ index: Int) -> SIMD2<Float> {
        let tap = taps[index]
        return tap.gain * memory[slot(tap.frames)].x
    }

    @inline(__always)
    private func reflections() -> SIMD2<Float> {
        var x = SIMD2<Float>.zero
        if filled >= repeatTime {
            // The last tap bounds the whole set. Keep the order of
            // accumulation but expose the independent loads to the CPU.
            if count == 7 {
                x += reflect(0)
                x += reflect(1)
                x += reflect(2)
                x += reflect(3)
                x += reflect(4)
                x += reflect(5)
                x += reflect(6)
            } else {
                for i in 0..<count { x += reflect(i) }
            }
        } else {
            for i in 0..<count {
                let tap = taps[i]
                x += tap.gain * read(tap.frames)
            }
        }
        return x
    }

    #if arch(arm64)
    // A group reads four consecutive mono frames. Near the end of
    // the delay ring, wrap each read before touching the late field.
    @inline(__always)
    private func readFour(_ delay: Int) -> SIMD4<Float> {
        let i = slot(delay)
        if i &+ 4 <= capacity {
            return SIMD4(memory[i].x, memory[i &+ 1].x, memory[i &+ 2].x, memory[i &+ 3].x)
        }
        return SIMD4(memory[i].x, memory[slot(delay &- 1)].x, memory[slot(delay &- 2)].x,
                     memory[slot(delay &- 3)].x)
    }

    @inline(__always)
    private func earlyReflections() -> (SIMD4<Float>, SIMD4<Float>) {
        var l = SIMD4<Float>.zero, r = l
        for k in 0..<count {
            let tap = taps[k]
            let x = readFour(tap.frames)
            l += x * tap.gain.x
            r += x * tap.gain.y
        }
        return (l, r)
    }
    #endif

    // The two butterfly stages across lines and a final butterfly within
    // each pair form H8/sqrt(8). Only the damping and T60 terms take
    // energy out of this feedback loop.
    @inline(__always)
    private func fold(_ x: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(x.x + x.y, x.x - x.y) * 0.35355338
    }

    @inline(__always)
    private mutating func diffuse(_ injection: Float) -> SIMD2<Float> {
        let p = a.read(memory, filled, high)
        let q = b.read(memory, filled, high)
        let r = c.read(memory, filled, high)
        let s = d.read(memory, filled, high)
        let e = p + q, f = p - q, g = r + s, h = r - s
        let direct = SIMD2<Float>(repeating: injection * 0.25)
        let cross = SIMD2<Float>(injection, -injection) * 0.25
        a.write(memory, fold(e + g) + direct)
        b.write(memory, fold(f + h) + cross)
        c.write(memory, fold(e - g) - cross)
        d.write(memory, fold(f - h) + direct)
        return (f + g) * 0.5
    }

    mutating func process(_ input: SIMD2<Float>) -> SIMD2<Float> {
        step(input, system: false)
    }

    @inline(__always)
    mutating func system(_ x: Float) -> SIMD2<Float> {
        step(.init(repeating: x), system: true)
    }

    mutating func applySystem(_ mix: Mix, _ frames: Int, _ gain: SIMD2<Float>, chorus: Bool) {
        @inline(__always)
        func send(_ wet: SIMD2<Float>, _ i: Int) {
            let level = wet * gain
            let out = chorus ? SIMD2(mix.insertL[i], mix.insertR[i]) + level : level
            mix.left[i] += out.x
            mix.right[i] += out.y
        }
        var i = 0
        #if arch(arm64)
        // All taps are between first and repeatTime. Read four earlier
        // samples per tap only when none can be written in this group
        // or invalidated by a tail ending within the block.
        if first >= 4 && filled >= repeatTime && tail > frames && silent &+ frames < capacity {
            while i &+ 4 <= frames {
                let (left, right) = earlyReflections()
                for j in 0..<4 {
                    let x = SIMD2<Float>(repeating: mix.room[i &+ j])
                    send(step(x, system: true, early: SIMD2(left[j], right[j])), i &+ j)
                }
                i &+= 4
            }
        }
        #endif
        while i < frames {
            send(system(mix.room[i]), i)
            i &+= 1
        }
    }

    @inline(__always)
    private mutating func step(_ input: SIMD2<Float>, system: Bool,
                               early: SIMD2<Float>? = nil) -> SIMD2<Float> {
        if input != .zero {
            tail = lifetime
        } else if tail == 0 { return .zero }
        var mono: Float
        if cutLow || cutHigh {
            var x = SIMD2(Double(input.x), Double(input.y))
            if cutLow { x = hp.step(x) }
            if cutHigh { x = lp.step(x) }
            mono = Float(0.5 * (x.x + x.y))
        } else {
            mono = (input.x + input.y) * 0.5
        }
        let repeatSample = feedback != 0 || (!system && echo) ? read(repeatTime) : 0
        let sample = mono.plusProduct(repeatSample, feedback)
        var out = SIMD2<Float>.zero
        if !system && echo {
            out = .init(repeating: repeatSample)
        } else {
            out = early ?? reflections()
            if system || ambience {
                out = out * earlyLevel + diffuse(read(late)) * lateLevel
            } else {
                damping += (out - damping) * high
                out = damping * earlyLevel
            }
        }
        memory[pos] = SIMD2(sample, 0)
        filled = min(capacity, filled &+ 1)
        pos &+= 1
        if pos == capacity { pos = 0 }
        tail &-= 1
        // Wait for a complete history window below -150 dB. Checking a
        // single quiet sample could cut off a spaced echo or a pre-delay.
        if input == .zero && abs(sample) < 3e-8 && max(abs(out.x), abs(out.y)) < 3e-8 {
            silent &+= 1
        } else { silent = 0 }
        if tail == 0 || silent >= capacity { clear() }
        return out
    }
}
