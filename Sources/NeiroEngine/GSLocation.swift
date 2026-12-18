// SPDX-License-Identifier: MIT
import Darwin

// Approximate an azimuth with interaural time and level differences,
// plus extra high-frequency loss behind the listener. No measured HRTF
// or model-specific impulse response is required.
struct GSLocation {
    typealias Pair = SIMD2<Double>
    private var head = Phase()
    private var line: GSLine
    private var shade = Pair.zero
    private var length = 0.0, skew = 0.0

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        line = GSLine(history)
        line.setSpan(0.0007 * rate)
    }

    var drained: Bool { line.drained && max(abs(shade.x),abs(shade.y)) < 1e-30 }

    mutating func clear() {
        line.clear()
        shade = .zero
    }

    mutating func configure(_ type: UInt16, _ p: SIMD32<UInt8>, _ rate: Double, reset: Bool) {
        let turn = type == 0x0170 && p[6] != 0
        if !turn || reset {
            let azimuth = min(15, max(-15, (Int(p[3]) + 2) / 4 - 16)) * 12
            head.position = Phase.offset(azimuth)
        }
        head.set(turn ? gsRate(p[4]) : 0, rate)
        if turn && p[5] == 0 { head.increment = 0 &- head.increment }
        length = (p[0x11] == 0 ? 0.00029 : 0.00065) * rate
        skew = p[0x11] == 0 ? 0.83 : 0.64
    }

    mutating func advance(_ frames: Int) { head.advance(frames) }

    mutating func process(_ input: Pair) -> Pair {
        let mono = (input.x + input.y) * 0.5
        let direction = head.pair(1 << 62)
        let attenuation = Pair(max(0, direction.x), max(0, -direction.x))
        let rear = max(0, -direction.y)
        line.push(Pair(repeating: mono))
        let pair = line.pair(attenuation * length)
        line.step()
        head.advance(1)
        let damping = 1 - attenuation * 0.47 - 0.43 * rear
        shade += (pair - shade) * damping
        return shade * (1 - attenuation * skew) * (1 - 0.15 * rear)
    }
}
