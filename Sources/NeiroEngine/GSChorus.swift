// SPDX-License-Identifier: MIT
import Darwin

// Stereo modulation shares one ring with the other mutually exclusive
// insertion programs. Flanger feedback comes from the preceding sample
// even at zero pre-delay. The dry path is never delayed.
struct GSChorus {
    typealias Pair = SIMD2<Double>
    private var line: GSLine
    private var phase = Phase(), secondary = Phase(), held = Phase()
    private var offset: UInt64 = 0, separation: UInt64 = 0
    private var pre = StereoSection()
    private var preShape: UInt8 = 0, cutoff: UInt8 = 0
    private var level = Pair.zero
    private var base = 0.0, width = 0.0, feedback = 0.0, wet = 0.0
    private var variant: UInt16 = 0
    private var brightness = 0.0
    private var summed = false, additive = false
    private var delays = SIMD8<Double>.zero, widths = SIMD8<Double>.zero, pans = SIMD8<Double>.zero

    init(_ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        line = GSLine(history)
    }

    var drained: Bool { line.drained && pre.drained && level == .zero }

    mutating func clear() {
        line.clear()
        level = .zero
        pre.clear()
    }

    mutating func configure(_ type: UInt16, _ p: SIMD32<UInt8>, _ gs: GSCurves, _ rate: Double, reset: Bool) {
        variant = type
        summed = false
        additive = false
        let filtered = type == 0x0123 || type == 0x0142
        let index = filtered ? 5 : 3
        if reset {
            phase = Phase()
            secondary = Phase()
            held = Phase()
        }
        if filtered && (reset || preShape != p[3] || cutoff != p[4]) {
            preShape = p[3]
            cutoff = p[4]
            pre = StereoSection(preShape == 1 ? .lowPass : .highPass, corner: gs.cutoff(cutoff))
        }
        if !filtered { preShape = 0 }
        base = Double(gsPreDelay(p[index])) * (rate * 0.0001)
        phase.set(gsRate(p[index + 1]), rate)
        width = Double(p[index + 2]) / 127 * (type <= 0x0124 ? 0.002 : 0.005) * rate
        offset = Phase.offset(filtered ? Int(p[9]) * 2 : 180)
        feedback = 0
        wet = Double(p[0x12]) / 127
        var longest = base + 2 * width
        switch type {
        case 0x0123:
            feedback = gsFeedback(p[8])
        case 0x0124:
            feedback = gsFeedback(p[6])
            offset = Phase.offset(Int(p[7]) * 2)
            secondary.set(gsRate(p[8]), rate)
        case 0x0140:
            // Six voices spaced by 60 degrees. Time, depth and pan
            // deviations are symmetric about the midpoint of the cluster.
            for i in 0..<6 {
                let d = Double(i) - 2.5
                delays[i] = max(0, base + d * Double(p[6]) * 0.0001 * rate)
                widths[i] = (Double(p[5]) + d * Double(Int(p[7]) - 64)).clamped(0, 127) * (0.005 * rate / 127)
                pans[i] = d * (Double(p[8]) / 50)
                longest = max(longest, delays[i] + 2 * widths[i])
            }
        case 0x0141:
            offset = Phase.offset(Int(p[6]) * 2)
            secondary.set(gsRate(p[7]), rate)
            separation = Phase.offset(Int(p[8]) * 180 / 127)
        case 0x0143:
            offset = Phase.offset(Int(p[6]) * 2)
        case 0x0144:
            brightness = p[0x11] == 0 ? 0.55 : 0.24
        default: break
        }
        line.setSpan(longest)
    }

    // The serial and parallel combinations use a mono send and keep
    // the dry signal on its original channels. The multi programs have
    // a separate return level, instead of a dry/wet balance.
    mutating func stage(flange: Bool, preDelay: UInt8, speed: UInt8, depth: UInt8,
                        fb: UInt8, mix: UInt8, rate: Double, reset: Bool,
                        mono: Bool = false, additive: Bool = false,
                        lowPass: Double = 0, updateFilter: Bool = false) {
        variant = 0
        summed = true
        self.additive = additive
        if reset { phase = Phase() }
        preShape = lowPass > 0 ? 1 : 0
        if reset || updateFilter {
            pre = preShape == 0 ? StereoSection() : StereoSection(.lowPass, corner: lowPass)
        }
        base = Double(gsPreDelay(preDelay)) * rate / 10000
        phase.set(additive ? Double(Int(speed) + 1) / 20 : gsRate(speed), rate)
        width = Double(depth) / 127 * (flange ? 0.002 : 0.005) * rate
        offset = mono ? 0 : 1 << 63
        feedback = flange ? gsFeedback(fb) : 0
        wet = Double(mix) / 127
        line.setSpan(base + 2 * width)
    }

    mutating func advance(_ frames: Int) {
        if frames <= 0 { return }
        let initial = secondary.position
        phase.advance(frames)
        if variant == 0x0141 { secondary.advance(frames) }
        if variant == 0x0124 {
            secondary.advance(frames)
            if frames == 1 {
                if secondary.position < initial { held.position = phase.position }
            } else if secondary.position < initial || UInt64(frames) > UInt64.max / secondary.increment {
                let back = secondary.position / secondary.increment
                held.position = phase.position &- phase.increment &* back
            }
        }
    }

    private func hexa() -> Pair {
        var sum = Pair.zero
        for i in 0..<6 {
            let delay = delays[i] + widths[i] * (1 + phase.sine(Phase.offset(i * 60)))
            let x = line.pair(Pair(repeating: delay))
            sum += x * Pair(1 - pans[i], 1 + pans[i])
        }
        return sum * (1.0 / 6.0)
    }

    mutating func process(_ input: Pair) -> Pair {
        let source = summed ? Pair(repeating: (input.x + input.y) * 0.5) : input
        let x = preShape == 0 ? source : pre.step(source)
        line.push(x + level * feedback)
        var y: Pair
        if variant == 0x0140 {
            y = hexa()
        } else {
            let lfo = variant == 0x0124 ? held.pair(offset) : phase.pair(offset)
            y = line.pair(base + width * (1 + lfo))
            if variant == 0x0141 {
                y *= 0.5 + secondary.pair(separation) * 0.5
            } else if variant == 0x0143 {
                y = (y + line.pair(base + width * (1 - lfo))) * 0.5
            } else if variant == 0x0144 {
                y += Pair(y.x - y.y, y.y - y.x) * brightness
            }
        }
        level = feedback == 0 ? .zero : y
        line.step()
        advance(1)
        return input * (additive ? 1 : 1 - wet) + y * wet
    }
}
