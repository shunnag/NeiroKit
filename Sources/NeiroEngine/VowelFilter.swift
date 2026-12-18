// SPDX-License-Identifier: MIT
import Darwin

// MU100 p. 21 specifies the vowels and the mono signal path. The formant
// centers below are our own coarse voicing on the XG frequency grid,
// informed by Japanese vowel measurements (J. Radio Res. Labs 16, table 2).
// The last resonator adds a common high band. No speech samples are used.
struct VowelFilter {
    private typealias V = SIMD4<Double>
    private let rate: Double
    private var g = V.zero, target = V.zero, delta = V.zero
    private var s1 = V.zero, s2 = V.zero
    private var drive = DriveCurve(), amount = 1.0, volume = 1.0, decay = 0.0
    private var envelope = 0.0, remaining = 0, speed = 0

    init(_ rate: Double) { self.rate = rate }

    mutating func clear() {
        g = target
        remaining = 0
        s1 = .zero
        s2 = .zero
        envelope = 0
        drive = DriveCurve()
    }

    var drained: Bool {
        drive.drained && (s1 * s1 + s2 * s2).max() < 1e-140
    }

    mutating func configure(_ p: XGProgram, _ corners: FilterCorners, _ curves: XGCurves, sounding: Bool) {
        configure(vowel: p[1], speed: p[2], drive: p[3], level: p[4], corners, curves, sounding: sounding)
    }

    mutating func configure(vowel: Int, speed newSpeed: Int, drive: Int, level: Int,
                            _ corners: FilterCorners, _ curves: XGCurves, sounding: Bool) {
        let indices: SIMD4<Int>
        switch vowel {
        case 1: indices = SIMD4(24, 41, 44, 45) // i
        case 2: indices = SIMD4(25, 36, 42, 45) // u
        case 3: indices = SIMD4(28, 40, 43, 45) // e
        case 4: indices = SIMD4(27, 33, 43, 45) // o
        default: indices = SIMD4(30, 36, 43, 45) // a
        }
        let next = V(corners[indices.x], corners[indices.y], corners[indices.z], corners[indices.w])
        if !sounding {
            g = next
            remaining = 0
        } else if next != target || (remaining > 0 && speed != newSpeed) {
            remaining = max(1, Int((rate * 0.3 / Double(newSpeed)).rounded()))
            delta = (next - g) / Double(remaining)
        }
        speed = newSpeed
        target = next
        amount = exp2(Double(drive) * (6.0 / 127)) - 1
        volume = Double(level) / 64
        decay = curves.peakDecay
    }

    mutating func process(_ input: SIMD2<Double>) -> SIMD2<Double> {
        if remaining > 0 {
            remaining -= 1
            g = remaining == 0 ? target : g + delta
        }
        let x = 0.5 * (input.x + input.y)
        envelope = max(abs(x), envelope * decay)
        let excited = drive.sample(x * amount, edge: 0.35)
        let source = x + 0.8 * envelope * excited
        let damping = V(0.18, 0.11, 0.10, 0.09)
        let band = (s1 + (source - s2) * g) / (1 + g * (g + damping))
        s1 = band * 2 - s1
        s2 += band * g * 2
        let y = (band * V(0.32, 0.14, 0.07, 0.025)).sum()
        return .init(repeating: y * volume)
    }
}
