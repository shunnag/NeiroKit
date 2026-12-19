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

// MU100 tables 2 and 7. Interpolate the longer offsets in tenths of ms.
func xgOffsetMS(_ n: Int) -> Double {
    if n <= 100 { return Double(n) * 0.1 }
    if n <= 105 { return 10 + Double(n - 100) * 1.1 }
    return (155 + (Double(n - 105) * (345.0 / 22.0)).rounded()) * 0.1
}

func xgDelayMS(_ n: Int) -> Double {
    (1 + (Double(n) * (3999.0 / 127.0)).rounded()) * 0.1
}

// Slot-local LFO, all-pass sections and a stereo delay. The delay memory
// also serves the fixed-tap programs, but those cannot run at the same
// time in this slot. A program change invalidates it in constant time.
struct XGMotion {
    private var phase = Phase(), second = Phase(), offset: UInt64 = 0
    private var offsetL = PitchAlignment(), offsetR = PitchAlignment()
    private var sharedPitch = false
    private var lPan = SIMD2<Double>.zero, rPan = SIMD2<Double>.zero
    private var base = SIMD2<Double>.zero, reversed = false
    let curves: XGCurves
    private let rate: Double
    private let stages: UnsafeMutablePointer<SIMD2<Double>>
    private let buffer: UnsafeMutableBufferPointer<SIMD2<Float>>
    private var history: UnsafeMutableBufferPointer<SIMD2<Float>>
    private var attacks: GSLine
    private var pos = 0, filled = 0, tail = 0, count = 0
    private var depth = 0.0, amount = 0.0, width = 0.0, center = 0.0
    private var resonance = 0.0, feedback = 0.0
    private var loop = SIMD2<Double>.zero
    private var s1 = SIMD2<Double>.zero, s2 = SIMD2<Double>.zero
    private var shape = 0, stereo = false

    init(_ rate: Double, _ curves: XGCurves, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>, _ storage: Storage) throws {
        self.rate = rate
        self.curves = curves
        self.buffer = history
        self.history = history
        attacks = GSLine(.init(rebasing: history[(history.count / 2)...]))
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
        if restart { phase.position = 0; second.position = 0 }
        offsetL = PitchAlignment()
        offsetR = PitchAlignment()
        sharedPitch = !stereo && phase.increment == second.increment && phase.position == second.position
        pos = 0
        filled = 0
        attacks.clear()
        tail = 0
        loop = .zero
        s1 = .zero
        s2 = .zero
        stages.update(repeating: .zero, count: count)
    }

    mutating func configure(_ p: XGProgram, variation: Bool) {
        history = buffer
        phase.set(xgLFOFrequency(p[1]), rate)
        depth = Double(p[2]) / 127
        amount = Double(p[3]) / 127
        shape = p[4]
        count = 0
        offset = 0
        stereo = false
        feedback = 0
        switch p.msb {
        case 0x41...0x44:
            stereo = p.msb == 0x43 || p[15] != 0
            width = rate * depth * (p.msb == 0x43 ? 0.0016 : 0.004)
            center = max(width, xgOffsetMS(p[p.msb == 0x44 ? 3 : 4]) * rate / 1000)
            if p.msb != 0x44 { feedback = Double(p[3] - 64) / 68 }
            offset = p.msb == 0x43 ? Phase.offset((p[14] - 64) * 3) : 1 << 62
        case 0x50, 0x57:
            let detune = p.msb == 0x57
            if detune {
                base = SIMD2(xgOffsetMS(p[2]), xgOffsetMS(p[3])) * (rate / 1000)
            } else {
                base = .init(repeating: xgDelayMS(p[2]) * rate / 1000)
                feedback = Double(p[5] - 64) / 64
                lPan = Self.pan(p[11]) * (Double(p[12]) / 127)
                rPan = Self.pan(p[13]) * (Double(p[14]) / 127)
            }
            width = max(8, (rate * 0.04).rounded())
            if !detune {
                // Only Variation can select Pitch Change. Each half of
                // its 1.486 s line covers 400 ms plus both pitch windows.
                history = .init(rebasing: buffer[..<(buffer.count / 2)])
                attacks.setSpan(base.x + width)
            }
            let coarse = Double(p[1] - 64) * (detune ? 1 : 100)
            let cents = detune ? SIMD2(coarse, -coarse)
                               : SIMD2(coarse + Double(p[3] - 64), coarse + Double(p[4] - 64))
            phase.increment = shiftIncrement(cents.x)
            second.increment = shiftIncrement(cents.y)
            // MU100 Pitch Change sums both inputs before its two heads.
            // Reuse the result only with identical histories and clocks.
            // Ensemble Detune has separate left and right input paths.
            sharedPitch = !detune && (filled == 0 || sharedPitch) &&
                phase.increment == second.increment && phase.position == second.position
            stereo = detune
            reversed = p.lsb == 1
        case 0x58:
            center = xgOffsetMS(p[1]) * rate / 1000
            reversed = p[2] == 1
        case 0x56:
            // Two radii (roughly 19 and 15 cm), counter-rotating at
            // the selected speed. Aim the mics at the same two azimuths.
            base = SIMD2(0.00055 * depth, 0.00044 * amount) * rate
            offset = Phase.offset(p[12] * 3)
            lPan = SIMD2(min(1, Double(127 - p[4]) / 63), min(1, Double(p[4] - 1) / 63))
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
            center = curves.sweep[p[3]].x
            feedback = Double(p[4] - 64) / 68
        case 0x4e:
            center = curves.sweep[p[3]].y
            resonance = 10 / Double(p[4])
        default: break
        }
    }

    mutating func speed(_ code: Int) {
        phase.set(xgLFOFrequency(code), rate)
    }

    mutating func cutoff(_ code: Int) {
        center = curves.sweep[code].y
    }

    private static func pan(_ code: Int) -> SIMD2<Double> {
        let angle = Double(code - 1) * Double.pi / 252
        return SIMD2(cos(angle), sin(angle))
    }

    private func shiftIncrement(_ cents: Double) -> UInt64 {
        let step = (1 - exp2(cents / 1200)) / width
        return UInt64(bitPattern: Int64((step * Phase.cycle).rounded()))
    }

    mutating func advance(_ frames: Int) {
        phase.position &+= phase.increment &* UInt64(frames)
        second.position &+= second.increment &* UInt64(frames)
    }

    // Keep the existing exclusive access through tap, voice and shift.
    // A nonmutating receiver here can copy the entire modulation state
    // for every delay read in Release package builds. These helpers only
    // read history. push and move still control the write and cursor.
    //
    // Linear interpolation of a causal tap. Zero delay returns the
    // current input, and partial first taps never read stale memory.
    @inline(__always)
    private mutating func tap(_ distance: Double, _ channel: Int) -> Double {
        let n = Int(distance)
        if n >= filled { return 0 }
        let index = pos &- n
        let i = index < 0 ? index &+ history.count : index
        let x = Double(history[i][channel])
        let y = n &+ 1 == filled ? 0 : Double(history[i == 0 ? history.count &- 1 : i &- 1][channel])
        return x.addingProduct(y - x, distance - Double(n))
    }

    private mutating func push(_ pair: SIMD2<Double>) {
        history[pos] = SIMD2(Float(pair.x), Float(pair.y))
        filled = min(filled &+ 1, history.count)
    }

    private mutating func move(_ active: Bool, _ limit: Double) {
        pos &+= 1
        if pos == history.count { pos = 0 }
        if active { tail = Int(limit) + 2 }
        else if tail > 0 { tail -= 1 }
    }

    // Hann windows on two heads half a cycle apart add to unity. The tap
    // speed follows the requested pitch ratio, including negative shifts.
    @inline(__always)
    private mutating func shift(_ head: Phase, _ ch: Int, _ align: PitchAlignment) -> Double {
        if head.increment == 0 { return tap(base[ch], ch) + (attacks.drained ? 0 : attacks.tap(base[ch], 0)) }
        let t = Double(head.position) / Phase.cycle
        let weight = 0.5 - 0.5 * head.sine(1 << 62)
        let first = base[ch] + width * t, last = base[ch] + width * (t < 0.5 ? t + 0.5 : t - 0.5)
        var a = tap(first + align.first, ch)
        var b = tap(last + align.second, ch)
        if !attacks.drained {
            a += attacks.tap(first, 0)
            b += attacks.tap(last, 0)
        }
        return b.addingProduct(weight, a - b)
    }

    private mutating func detune(_ pair: SIMD2<Double>, ensemble: Bool, layer: SIMD2<Float>?) -> SIMD2<Double> {
        let attack = SIMD2<Double>(layer ?? .zero)
        let source = (pair - attack.y) + loop * feedback
        let unison = phase.increment == 0 || second.increment == 0
        if attack.x != 0 || !attacks.drained {
            attacks.push(SIMD2(unison ? attack.y : attack.x, 0))
            if attacks.drained { attacks.clear() }
        }
        push(source)
        let left = PitchHistory(samples: history, position: pos, available: filled - 1, channel: 0)
        offsetL.update(phase, width, base.x, rate, left, enabled: layer != nil)
        let a = shift(phase, 0, offsetL)
        let out: SIMD2<Double>
        if sharedPitch {
            offsetR = offsetL
            out = .init(repeating: a)
        } else {
            let right = PitchHistory(samples: history, position: pos, available: filled - 1, channel: 1)
            offsetR.update(second, width, base.y, rate, right, enabled: layer != nil)
            out = SIMD2(a, shift(second, 1, offsetR))
        }
        if !attacks.drained { attacks.step() }
        let extra = ensemble ? 0 : PitchAlignment.tail(rate)
        move(source != .zero || attack.x != 0, max(base.x, base.y) + width + extra)
        advance(1)
        if ensemble { return out }
        loop = reversed ? SIMD2(out.y, out.x) : out
        return lPan * out.x + rPan * out.y
    }

    @inline(__always)
    private mutating func voice(_ l: Double, _ r: Double) -> SIMD2<Double> {
        SIMD2(tap(center + width * l, 0), tap(center + width * r, 1))
    }

    private mutating func modulate(_ x: SIMD2<Double>, _ type: Int, _ l: Double, _ r: Double,
                                   _ q: Double) -> SIMD2<Double> {
        let source = x + loop * feedback
        push(source)
        var out = voice(l, r)
        if type == 0x42 || type == 0x44 {
            // Three phases, with quadrature between the stereo outputs.
            let a = -0.5 * l, b = 0.8660254037844386 * q
            let c = -0.5 * q, d = 0.8660254037844386 * l
            out += voice(a + b, c - d) + voice(a - b, c + d)
            if type == 0x44 {
                out += voice(-l, -r) + voice(-a - b, -c + d) + voice(-a + b, -c - d)
                out *= 1.0 / 6
            } else {
                out *= 1.0 / 3
            }
        }
        move(source != .zero, center + width)
        if feedback != 0 { loop = out }
        return out
    }

    // First-order complementary crossover. The shelves and independent
    // motion depths follow the split (MU100 p. 15 and MU100B, Japanese, p. 104).
    mutating func split(_ x: SIMD2<Double>, _ k: Double) -> SIMD2<Double> {
        let sample = (x.x + x.y) * 0.5
        let v = (sample - s1.x) * k
        let bass = s1.x + v
        s1.x = bass + v
        return SIMD2(bass, sample - bass)
    }

    mutating func rotor(_ pair: SIMD2<Double>) -> SIMD2<Double> {
        let level = pair * lPan
        push(level)
        let turn = phase.pair(offset)
        let across = SIMD2(phase.sine(1 << 62), phase.sine((1 << 62) &- offset))
        let bass = SIMD2(tap(base.x * (1 - turn.x), 0), tap(base.x * (1 - turn.y), 0))
        let horn = SIMD2(tap(base.y * (1 - across.x), 1), tap(base.y * (1 - across.y), 1))
        move(level != .zero, 2 * base.x)
        advance(1)
        return bass * (1 + (0.42 * depth) * turn) + horn * (1 + (0.8 * amount) * across)
    }

    private mutating func vibrato(_ pair: SIMD2<Double>, _ l: Double, _ r: Double) -> SIMD2<Double> {
        if width == 0 { return pair }
        push(pair)
        let out = SIMD2(tap(width * (1 + l), 0), tap(width * (1 + r), 1))
        move(pair != .zero, 2 * width)
        return out
    }

    @inline(__always)
    private func cascade(_ input: SIMD2<Double>, _ a: SIMD2<Double>, _ n: Int) -> SIMD2<Double> {
        var x = input
        for i in 0..<n {
            let y = stages[i] - a * x
            stages[i] = x + a * y
            x = y
        }
        return x
    }

    private mutating func phaser(_ pair: SIMD2<Double>, _ l: Double, _ r: Double) -> SIMD2<Double> {
        let sweep = SIMD2(repeating: 1.0) + SIMD2(l, r) * (0.85 * depth)
        let k = sweep * sweep * center
        let one = SIMD2<Double>(repeating: 1)
        let a = (one - k) / (one + k)
        let signal = pair + loop * feedback
        // The default phaser uses six stages. The fixed trip count lets
        // the compiler keep all six stereo stages in registers.
        let x = count == 6 ? cascade(signal, a, 6) : cascade(signal, a, count)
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

    // A mono system return has identical inputs. Both Chorus and
    // Flanger use one tap per side and need no third oscillator.
    @inline(__always)
    mutating func chorus(_ value: Float) -> SIMD2<Float> {
        let signals = phase.pair(offset)
        advance(1)
        let x = SIMD2<Double>(repeating: Double(value)) + loop * feedback
        push(x)
        let y = voice(signals.x, signals.y)
        move(x != .zero, center + width)
        if feedback != 0 { loop = y }
        return SIMD2(Float(y.x), Float(y.y))
    }

    mutating func process(_ pair: SIMD2<Double>, type: Int, attack: SIMD2<Float>?) -> SIMD2<Double> {
        let mono = SIMD2<Double>(repeating: 0.5 * (pair.x + pair.y))
        let x = stereo ? pair : mono
        if type == 0x50 || type == 0x57 { return detune(x, ensemble: type == 0x57, layer: attack) }
        if type == 0x58 {
            push(mono)
            let y = tap(center, 0)
            move(mono != .zero, center)
            return SIMD2(y, reversed ? -y : y)
        }
        let signals = phase.pair(offset == 0 ? 1 << 62 : offset)
        let wave = signals.x, other = offset == 0 ? wave : signals.y
        let front = offset == 0 || offset == 1 << 62 ? signals.y : phase.sine(1 << 62)
        let saw = Double(Int64(bitPattern: phase.position)) / (0.5 * Phase.cycle)
        advance(1)
        switch type {
        case 0x41...0x44: return modulate(x, type, wave, other, front)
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
            let distance = shape == 3 || shape == 4 ? 1 - (1 - wave) * 0.35 * amount : 1
            return mono * SIMD2(sqrt(1 - pan), sqrt(1 + pan)) * distance
        case 0x48: return phaser(x, wave, other)
        default: return wah(pair, wave)
        }
    }
}
