// SPDX-License-Identifier: MIT
import Darwin

// MU100 table 1. A 44.1 kHz / 2^20 grid with piecewise doubled
// increments fits all but seven rounded entries in the published table.
func xgLFOFrequency(_ code: Int) -> Double {
    switch code {
    case 12: return 0.51
    case 17: return 0.72
    case 46: return 1.94
    case 51: return 2.15
    case 72: return 3.37
    case 95: return 8.08
    case 110: return 16.2
    default: break
    }
    let steps = min(64, code) + 2 * min(12, max(0, code - 64))
        + 4 * min(12, max(0, code - 76)) + 8 * min(13, max(0, code - 88))
        + 16 * min(12, max(0, code - 101)) + 32 * min(12, max(0, code - 113))
        + 64 * max(0, code - 125)
    let precision = code >= 101 ? 10.0 : 100.0
    return (Double(steps) * (44100.0 / 1048576) * precision).rounded() / precision
}

private struct Phase {
    var position: UInt64 = 0, increment: UInt64 = 0
    static let cycle = 18446744073709551616.0

    mutating func set(_ hz: Double, _ rate: Double) {
        increment = UInt64((Self.cycle * (hz / rate)).rounded())
    }

    static func offset(_ degrees: Int) -> UInt64 {
        UInt64(Self.cycle * (Double((degrees + 360) % 360) / 360))
    }

    @inline(__always)
    func sine(_ shift: UInt64 = 0) -> Double {
        // Fold onto [-pi/2, pi/2]. A bounded polynomial avoids a library
        // range reduction and leaves no cumulative error in the oscillator.
        let f = Double(Int64(bitPattern: position &+ shift)) / (0.5 * Self.cycle)
        let x = Double.pi * (f < -0.5 ? -1 - f : (f > 0.5 ? 1 - f : f))
        let z = x * x
        var y = (1.0 / 362880).addingProduct(z, -1.0 / 39916800)
        y = (-1.0 / 5040).addingProduct(z, y)
        y = (1.0 / 120).addingProduct(z, y)
        y = (-1.0 / 6).addingProduct(z, y)
        return x * 1.0.addingProduct(z, y)
    }
}

// Slot-local LFO, all-pass sections and a stereo delay. The delay memory
// also serves the fixed-tap programs, but those cannot run at the same
// time in this slot. A program change invalidates it in constant time.
struct XGMotion {
    private var phase = Phase(), offset: UInt64 = 0
    private let rate: Double
    private let stages: UnsafeMutablePointer<SIMD2<Double>>
    private let history: UnsafeMutableBufferPointer<SIMD2<Float>>
    private var pos = 0, filled = 0, tail = 0, count = 0
    private var depth = 0.0, amount = 0.0, width = 0.0, center = 0.0
    private var resonance = 0.0, feedback = 0.0
    private var loop = SIMD2<Double>.zero
    private var s1 = SIMD2<Double>.zero, s2 = SIMD2<Double>.zero
    private var shape = 0, stereo = false

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>, _ storage: Storage) throws {
        self.rate = rate
        self.history = history
        stages = try storage.buffer(repeating: .zero, count: 12).baseAddress!
    }

    var drained: Bool {
        if tail > 0 { return false }
        let signal = SIMD2(abs(loop.x), abs(loop.y)) + SIMD2(abs(s1.x), abs(s1.y)) + SIMD2(abs(s2.x), abs(s2.y))
        if max(signal.x, signal.y) > 1e-70 { return false }
        for i in 0..<count where max(abs(stages[i].x), abs(stages[i].y)) > 1e-70 { return false }
        return true
    }

    mutating func clear(restart: Bool) {
        if restart { phase.position = 0 }
        pos = 0
        filled = 0
        tail = 0
        loop = .zero
        s1 = .zero
        s2 = .zero
        stages.update(repeating: .zero, count: count)
    }

    mutating func configure(_ p: XGProgram, variation: Bool) {
        phase.set(xgLFOFrequency(p[1]), rate)
        depth = Double(p[2]) / 127
        amount = Double(p[3]) / 127
        shape = p[4]
        count = 0
        offset = 0
        stereo = false
        switch p.msb {
        case 0x45:
            width = 0.00085 * rate * depth
        case 0x46:
            stereo = p[15] != 0
            width = 0.002 * rate * amount
            offset = Phase.offset((p[14] - 64) * 3)
        case 0x48:
            count = variation ? p[11] : min(6, p[11])
            stereo = p.lsb == 8
            offset = stereo ? Phase.offset((p[13] - 64) * 3) : (p[12] == 0 ? 0 : 1 << 63)
            center = tan(Double.pi * min(0.4, 70 * exp2(6.0 * amount) / rate))
            feedback = Double(p[4] - 64) / 68
        case 0x4e:
            center = tan(Double.pi * min(0.4, 95 * exp2(5.5 * amount) / rate))
            resonance = 10 / Double(p[4])
        default: break
        }
    }

    mutating func advance(_ frames: Int) {
        phase.position &+= phase.increment &* UInt64(frames)
    }

    // Linear interpolation of a causal tap. Zero delay returns the
    // current input, and partial first taps never read stale memory.
    private func tap(_ distance: Double, _ channel: Int) -> Double {
        let n = Int(distance)
        if n >= filled { return 0 }
        let i = pos < n ? pos + history.count - n : pos - n
        let x = Double(history[i][channel])
        let y = n + 1 == filled ? 0 : Double(history[i == 0 ? history.count - 1 : i - 1][channel])
        return x.addingProduct(y - x, distance - Double(n))
    }

    private mutating func vibrato(_ pair: SIMD2<Double>, _ l: Double, _ r: Double) -> SIMD2<Double> {
        if width == 0 { return pair }
        history[pos] = SIMD2(Float(pair.x), Float(pair.y))
        filled = min(filled + 1, history.count)
        let out = SIMD2(tap(width * (1 + l), 0), tap(width * (1 + r), 1))
        pos += 1
        if pos == history.count { pos = 0 }
        if pair != .zero { tail = Int(2 * width) + 2 }
        else if tail > 0 { tail -= 1 }
        return out
    }

    private mutating func phaser(_ pair: SIMD2<Double>, _ l: Double, _ r: Double) -> SIMD2<Double> {
        let sweep = SIMD2(repeating: 1.0) + SIMD2(l, r) * (0.85 * depth)
        let k = sweep * sweep * center
        let one = SIMD2<Double>(repeating: 1)
        let a = (one - k) / (one + k)
        var x = pair + loop * feedback
        for i in 0..<count {
            let y = stages[i] - a * x
            stages[i] = x + a * y
            x = y
        }
        loop = x
        return x
    }

    private mutating func wah(_ pair: SIMD2<Double>, _ wave: Double) -> SIMD2<Double> {
        // Trapezoidal state-variable filter. Both channels share the
        // swept cutoff. There is no per-sample coefficient allocation.
        let sweep = 1 + wave * 0.85 * depth
        let g = min(6, center * sweep * sweep)
        let band = (s1 + (pair - s2) * g) / (1 + g * (g + resonance))
        s1 = band * 2 - s1
        s2 += band * (2 * g)
        return band * sqrt(resonance)
    }

    mutating func process(_ pair: SIMD2<Double>, type: Int) -> SIMD2<Double> {
        let mono = SIMD2<Double>(repeating: 0.5 * (pair.x + pair.y))
        let x = stereo ? pair : mono
        let wave = phase.sine(), other = offset == 0 ? wave : phase.sine(offset)
        let front = phase.sine(1 << 62)
        let saw = Double(Int64(bitPattern: phase.position)) / (0.5 * Phase.cycle)
        advance(1)
        switch type {
        case 0x45:
            let pan = wave * (0.6 * depth)
            return vibrato(mono, front, -front) * SIMD2(1 - pan, 1 + pan)
        case 0x46:
            let gains = SIMD2(1 - 0.5 * depth * (1 - wave), 1 - 0.5 * depth * (1 - other))
            return vibrato(x, wave, other) * gains
        case 0x47:
            let v: Double
            switch shape {
            case 1: v = saw
            case 2: v = -saw
            case 3: v = -front
            case 4: v = front
            case 5: v = wave < 0 ? -1 : 1
            default: v = wave
            }
            let pan = v * depth
            let distance = 1 - (1 - (shape == 3 || shape == 4 ? wave : front)) * 0.35 * amount
            return mono * SIMD2(sqrt(1 - pan), sqrt(1 + pan)) * distance
        case 0x48: return phaser(x, wave, other)
        default: return wah(pair, wave)
        }
    }
}
