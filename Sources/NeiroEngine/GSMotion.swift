// SPDX-License-Identifier: MIT
import Darwin

extension Phase {
    mutating func advance(_ frames: Int) {
        position &+= increment &* UInt64(frames)
    }

    func wave(_ shape: UInt8, _ shift: UInt64 = 0) -> Double {
        let f = Double(position &+ shift) / Self.cycle
        switch shape {
        case 0: return 1 - 4 * abs(f - 0.5)
        case 1: return f < 0.5 ? 1 : -1
        case 2: return sine(shift)
        case 3: return 2 * f - 1
        default: return 1 - 2 * f
        }
    }
}

// Integrate a linear speed ramp in integer phase units. Advancing many
// silent frames and rendering those frames yield the same shaft angle.
private struct Shaft {
    var phase = Phase()
    private var target: UInt64 = 0, delta: UInt64 = 0
    private var duration = 0, remaining = 0

    mutating func configure(_ speed: UInt8, _ acceleration: UInt8, _ rate: Double, reset: Bool) {
        var next = Phase()
        next.set(gsRate(speed), rate)
        let ramp = max(1, Int((rate * 2.5 * exp2(-Double(acceleration >> 3) / 3)).rounded()))
        if reset {
            phase = next
            target = next.increment
            remaining = 0
        } else if target != next.increment || duration != ramp {
            target = next.increment
            remaining = ramp
            delta = UInt64(bitPattern: Int64(bitPattern: target &- phase.increment) / Int64(ramp))
        }
        duration = ramp
    }

    mutating func advance(_ frames: Int) {
        if frames <= 0 { return }
        if remaining == 0 { phase.advance(frames); return }
        let n = min(frames, remaining)
        let sum = UInt64(n) * UInt64(n - 1) / 2
        phase.position &+= phase.increment &* UInt64(n) &+ delta &* sum
        remaining -= n
        phase.increment = remaining == 0 ? target : phase.increment &+ delta &* UInt64(n)
        phase.advance(frames - n)
    }
}

struct GSRotor {
    typealias Pair = SIMD2<Double>
    private var woofer = Shaft(), horn = Shaft()
    private var split = 0.0, splitState = 0.0
    private var offset: UInt64 = 0
    private var gain = Pair.zero, width = Pair.zero
    private var line: GSLine

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        line = GSLine(history)
        let k = tan(Double.pi * min(0.4, 800 / rate))
        split = k / (1 + k)
        width = Pair(0.00084, 0.00036) * rate
        line.setSpan(2 * width.x)
    }

    var drained: Bool { abs(splitState) < 1e-70 && line.drained }

    mutating func configure(_ p: SIMD32<UInt8>, _ rate: Double, reset: Bool,
                            start i: Int = 3, speed: Int = 13) {
        let fast = p[speed] >= 64
        woofer.configure(p[i + (fast ? 1 : 0)], p[i+2], rate, reset: reset)
        horn.configure(p[i + (fast ? 5 : 4)], p[i+6], rate, reset: reset)
        if reset { horn.phase.position = 1 << 62 }
        gain = Pair(Double(p[i+3]), Double(p[i+7])) / 127
        offset = Phase.offset(Int(p[i+8]) * 180 / 127)
    }

    mutating func clear() {
        line.clear()
        splitState = 0
    }

    mutating func advance(_ frames: Int) {
        woofer.advance(frames)
        horn.advance(frames)
    }

    mutating func process(_ input: Pair) -> Pair {
        let sample = 0.5 * (input.x + input.y)
        let d = (sample - splitState) * split
        let low = splitState + d
        splitState = low + d
        line.push(Pair(low, sample - low) * gain)
        let bass = woofer.phase.pair(offset)
        let treble = horn.phase.pair(0 &- offset)
        let a = (1 - bass) * width.x, b = (1 - treble) * width.y
        let x = Pair(line.tap(a.x, 0), line.tap(a.y, 0))
        let y = Pair(line.tap(b.x, 1), line.tap(b.y, 1))
        line.step()
        advance(1)
        return x * (1 + bass * 0.42) + y * (1 + treble * 0.8)
    }
}

// A normalized all-pass lattice keeps a sweeping phaser passive even
// during large jumps of its manual control. The wah uses a two-pole
// state-variable filter so the same sweep can drive LPF or BPF.
struct GSSweep {
    typealias Pair = SIMD2<Double>
    private var a = Pair.zero, b = Pair.zero, c = Pair.zero, d = Pair.zero, last = Pair.zero
    private var phase = Phase()
    private var depth = 0.0, center = 0.0, resonance = 0.0, mix = 0.0
    private var envelope = 0.0, decay = 0.0, sense = 0.0
    private var bandPass = false
    private var shape: UInt8 = 0

    var drained: Bool {
        let sum = a*a + b*b + c*c + d*d + last*last
        return max(sum.x, sum.y) < 1e-140 && envelope < 1e-24
    }

    mutating func clear() {
        a = .zero
        b = .zero
        c = .zero
        d = .zero
        last = .zero
        envelope = 0
    }

    mutating func configure(_ code: UInt16, _ p: SIMD32<UInt8>, _ gs: GSCurves, _ curves: XGCurves,
                            _ rate: Double, reset: Bool, start i: Int = 3, rate2: Bool = false) {
        if reset { phase.position = 0 }
        let speed = p[i + (code == 0x0121 ? 4 : 1)]
        phase.set(rate2 ? Double(Int(speed) + 1) / 20 : gsRate(speed), rate)
        depth = Double(p[i + 2]) / 127
        switch code {
        case 0x0120:
            center = gs.manual(p[i])
            resonance = 0.93 * Double(p[i + 3]) / 127
            mix = Double(p[i + 4]) / 127
        case 0x0121:
            bandPass = p[i] == 1
            sense = Double(p[i + 1]) / 127 * (p[i + 6] == 0 ? -2 : 2)
            center = curves.sweep[Int(p[i + 2])].x
            resonance = 1.5 * exp2(-Double(p[i + 3]) * (4.0 / 127))
            depth = Double(p[i + 5]) / 127
            decay = curves.peakDecay
        default: shape = p[i]
        }
    }

    mutating func advance(_ frames: Int) { phase.advance(frames) }

    @inline(__always)
    private static func stage(_ input: Pair, _ state: inout Pair, _ pole: Double, _ feed: Double) -> Pair {
        let output = state * feed - input * pole
        state = state * pole + input * feed
        return output
    }

    mutating func phaser(_ pair: Pair, summed: Bool = false) -> Pair {
        let t = 1 + depth * 0.88 * phase.sine()
        phase.advance(1)
        let k = center * t * t
        let pole = (1 - k) / (1 + k)
        let feed = sqrt(max(0, 1 - pole * pole))
        let input = summed ? Pair(repeating: (pair.x + pair.y) * 0.5) : pair
        let x = input * (1 - resonance) + last * resonance
        let y = Self.stage(x, &a, pole, feed)
        let z = Self.stage(y, &b, pole, feed)
        let w = Self.stage(z, &c, pole, feed)
        last = Self.stage(w, &d, pole, feed)
        return pair + last * mix
    }

    mutating func wah(_ pair: Pair) -> Pair {
        envelope = max(max(abs(pair.x), abs(pair.y)), envelope * decay)
        let motion = 0.85 * depth * phase.sine() + sense * min(1, 3 * envelope)
        phase.advance(1)
        let t = max(0.05, 1 + motion)
        let g = min(6, center * t * t)
        let band = (a + (pair - b) * g) / (1 + g * (g + resonance))
        let low = b + band * g
        a = 2 * band - a
        b = 2 * low - b
        return bandPass ? band * sqrt(resonance) : low
    }

    mutating func level(_ pair: Pair, pan: Bool) -> Pair {
        let y = phase.wave(shape)
        let x = pan ? -y : y
        phase.advance(1)
        return pair * (1 - 0.5 * depth * (1 - Pair(x, y)))
    }
}
