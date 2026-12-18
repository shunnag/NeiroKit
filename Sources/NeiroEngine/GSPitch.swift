// SPDX-License-Identifier: MIT
import Darwin

// Two complementary grains with identical pitch slopes. Only the wet
// image uses the delay line. A zero interval reads the pre-delay directly.
struct GSPitch {
    typealias Pair = SIMD2<Double>
    private let rate: Double
    private var line: GSLine
    private var a = Phase(), b = Phase()
    private var panA = Pair.zero, panB = Pair.zero, delay = Pair.zero
    private var width = 1.0, wet = 0.0, feedback = 0.0, last = 0.0
    private var dual = false
    private var attackTail = 0, attackSpan = 0
    private var offsetA = PitchAlignment(), offsetB = PitchAlignment()

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        self.rate = rate
        line = GSLine(history)
    }

    mutating func clear() {
        line.clear()
        attackTail = 0
        offsetA = PitchAlignment()
        offsetB = PitchAlignment()
        last = 0
    }

    var drained: Bool { line.drained && abs(last) < 1e-20 }

    private func increment(_ coarse: UInt8, _ fine: UInt8) -> UInt64 {
        let cents = (Int(coarse) - 64) * 100 + (Int(fine) - 64) * 2
        let speed = (1 - exp2(Double(cents) / 1200)) / width
        return UInt64(bitPattern: Int64((speed * Phase.cycle).rounded()))
    }

    private func pan(_ v: UInt8) -> Pair {
        let x = (Double(v) - 64) / 63
        return Pair(min(1, 1 - x), min(1, 1 + x))
    }

    mutating func configure(_ type: UInt16, _ p: SIMD32<UInt8>, reset: Bool) {
        dual = type == 0x0160
        if reset { a = Phase(); b = Phase() }
        let mode = Int(p[dual ? 11 : 7])
        width = max(8, (SIMD8<Double>(8, 15, 25, 40, 65, 0, 0, 0)[mode] * rate / 1000).rounded())
        a.increment = increment(p[3], p[4])
        wet = Double(p[0x12]) / 127
        if dual {
            b.increment = increment(p[7], p[8])
            delay = Pair(Double(gsPreDelay(p[5])), Double(gsPreDelay(p[9]))) * (rate / 10000)
            panA = pan(p[6]) * (1 - Double(p[12]) / 127)
            panB = pan(p[10]) * (Double(p[12]) / 127)
            feedback = 0
        } else {
            delay = Pair(Double(gsPreDelay(p[6])) * rate / 10000, 0)
            panA = pan(p[8])
            feedback = gsFeedback(p[5])
        }
        line.setSpan(max(delay.x, delay.y) + width + PitchAlignment.tail(rate))
        attackSpan = Int(max(delay.x, delay.y) + width) + 3
    }

    mutating func advance(_ frames: Int) {
        a.advance(frames)
        if dual { b.advance(frames) }
    }

    @inline(__always)
    private func read(_ head: Phase, _ pre: Double, _ offset: PitchAlignment) -> Double {
        if head.increment == 0 { return line.tap(pre, 0) + line.tap(pre, 1) }
        let x = Double(head.position) / Phase.cycle
        let weight = 0.5 - 0.5 * head.sine(1 << 62)
        let y = x < 0.5 ? x + 0.5 : x - 0.5
        let first = pre + width * x, second = pre + width * y
        var u = line.tap(first + offset.first, 0)
        var v = line.tap(second + offset.second, 0)
        if attackTail > 0 {
            u += line.tap(first, 1)
            v += line.tap(second, 1)
        }
        return v.addingProduct(weight, u - v)
    }

    mutating func process(_ pair: Pair, attack: Pair) -> Pair {
        let mono = (pair.x + pair.y) * 0.5
        let unison = a.increment == 0 || (dual && b.increment == 0)
        let sample = mono - attack.y + gsLoopReturn(last * feedback)
        // Reuse the free side of the mono delay for the attack.
        // The return enters the feedback loop just once.
        line.push(Pair(sample, unison ? attack.y : attack.x))
        if attack.x != 0 { attackTail = attackSpan }
        else if attackTail > 0 { attackTail -= 1 }
        offsetA.update(a, width, delay.x, rate, line.pitchHistory)
        last = read(a, delay.x, offsetA)
        var shifted = panA * last
        if dual {
            offsetB.update(b, width, delay.y, rate, line.pitchHistory)
            shifted += panB * read(b, delay.y, offsetB)
        }
        advance(1)
        line.step()
        return pair * (1 - wet) + shifted * wet
    }
}
