// SPDX-License-Identifier: MIT
import Darwin

struct GSDelay {
    typealias Pair = SIMD2<Double>
    private let rate: Double
    private var line: GSLine
    private var code: UInt16 = 0
    private var phase = Phase(), shift: UInt64 = 0
    private var taps = SIMD4<Double>.zero, gains = SIMD4<Double>.zero
    private var polarity = Pair(repeating: 1), memory = Pair.zero
    private var feedback = 0.0, damping = 1.0, wet = 0.0, depth = 0.0
    private var cross = false, summed = false, additive = false
    private var time = 0.0, target = 0.0, glide = 0.0, steps = 0
    private var position = Pair(repeating: 1)
    private var spread = 0.0

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        self.rate = rate
        line = GSLine(history)
    }

    mutating func clear() {
        memory = .zero
        line.clear()
        time = target
        steps = 0
    }

    var drained: Bool { line.drained && max(abs(memory.x), abs(memory.y)) < 1e-20 }

    mutating func configure(_ type: UInt16, _ p: SIMD32<UInt8>, _ gs: GSCurves, reset: Bool) {
        code = type
        summed = false
        additive = false
        wet = Double(p[0x12]) / 127
        if reset {
            phase = Phase()
            depth = 0
            polarity = Pair(repeating: 1)
            taps = .zero
        }
        var damp = 10
        switch code {
        case 0x0150, 0x0151:
            taps.x = gsDelay(p[3], rate)
            taps.y = gsDelay(p[4], rate)
            feedback = gsFeedback(p[5])
            cross = p[6] == 1
            if code == 0x0151 {
                phase.set(gsRate(p[7]), rate)
                depth = rate * 0.002 * Double(p[8]) / 127
                shift = Phase.offset(2 * Int(p[9]))
            } else {
                polarity.x = p[7] == 0 ? 1 : -1
                polarity.y = p[8] == 0 ? 1 : -1
            }
        case 0x0152, 0x0153, 0x0157:
            let quad = type == 0x0153
            if quad { damp = 12 }
            feedback = gsFeedback(p[quad ? 11 : 6])
            for i in 0..<(quad ? 4 : 3) {
                taps[i] = type == 0x0157 ? gsDelay(p[3 + i], rate) : gsLongDelay(p[3 + i], rate)
                gains[i] = Double(p[7 + i]) / 127
            }
            spread = p[0x11] == 0 ? 0.45 : 0.22
        default:
            damp = 6
            feedback = gsFeedback(p[5])
            let pan = (Double(p[7]) - 64) / 63
            position = Pair(min(1, 1 - pan), min(1, 1 + pan))
            let next = gsLongDelay(p[3], rate, continuous: true)
            if reset || line.drained {
                target = next
                time = next
                steps = 0
            } else if next != target {
                target = next
                steps = max(1, Int(rate * 0.5 * exp2(-Double(p[4] >> 3) / 3)))
                glide = (target - time) / Double(steps)
            }
            taps.x = max(time, target)
        }
        damping = gsDamping(p[damp], gs)
        line.setSpan(max(max(taps.x, taps.y), max(taps.z, taps.w)) + 2 * depth)
    }

    mutating func stage(time: UInt8, fb: UInt8, hf: UInt8, mix: UInt8, _ gs: GSCurves,
                        additive: Bool = false) {
        code = 0x0150
        summed = true
        cross = false
        self.additive = additive
        depth = 0
        polarity = Pair(repeating: 1)
        let frames = additive ? Double(time) * rate / 200 : gsDelay(time, rate)
        taps = .init(repeating: frames)
        feedback = additive ? 0.98 * Double(fb) / 127 : gsFeedback(fb)
        damping = gsDamping(hf, gs)
        wet = Double(mix) / 127
        line.setSpan(frames)
    }

    mutating func advance(_ frames: Int) {
        if code == 0x0151 { phase.advance(frames) }
    }

    private mutating func filter(_ pair: Pair) -> Pair {
        if damping == 1 { memory = pair }
        else { memory += (pair - memory) * damping }
        return memory
    }

    private mutating func stereo(_ x: Pair) -> Pair {
        var delays = Pair(taps.x, taps.y)
        if code == 0x0151 {
            delays += (1 + phase.pair(shift)) * depth
            phase.advance(1)
        }
        // With delay zero, take the feedback path from one sample back.
        // Fractional offsets below one frame can still include direct input.
        let past = line.pair(Pair(max(1, delays.x), max(1, delays.y)))
        let returned = gsLoopReturn(filter(past) * feedback)
        line.push(x + (cross ? Pair(returned.y, returned.x) : returned))
        if delays.x < 1 || delays.y < 1 {
            let immediate = line.pair(delays)
            return Pair(delays.x < 1 ? immediate.x : past.x,
                        delays.y < 1 ? immediate.y : past.y) * polarity
        }
        return past * polarity
    }

    private mutating func multi(_ x: Pair) -> Pair {
        let first = code == 0x0154 ? time : taps.x
        let repeatTap = line.tap(max(1, first), 0)
        let y = gsLoopReturn(filter(Pair(repeating: repeatTap)) * feedback)
        line.push(Pair(repeating: (x.x + x.y) * 0.5) + y)
        let a = first < 1 ? line.tap(first, 0) : repeatTap
        if code == 0x0154 {
            if steps > 0 {
                steps -= 1
                time = steps == 0 ? target : time + glide
            }
            return position * a
        }
        let b = line.tap(taps.y, 0) * gains.y
        let c = line.tap(taps.z, 0) * gains.z
        if code == 0x0153 {
            // The four images alternate across the stereo field.
            let d = line.tap(taps.w, 0) * gains.w
            let one = a * gains.x
            return Pair(one + 0.33 * b + 0.67 * c, 0.67 * b + 0.33 * c + d)
        }
        var pair = Pair(b, c) + a * gains.x
        if code == 0x0157 { pair += Pair(b - c, c - b) * spread }
        return pair
    }

    mutating func process(_ input: Pair) -> Pair {
        let source = summed ? Pair(repeating: (input.x + input.y) * 0.5) : input
        let effect = code <= 0x0151 ? stereo(source) : multi(source)
        line.step()
        return input * (additive ? 1 : 1 - wet) + effect * wet
    }
}
