// SPDX-License-Identifier: MIT
import Darwin

// XG 1.35 p. 39, MU100 p. 22 and PSR-A3000 table 19.
// The clock uses the device's 44.1kHz reference even at another host
// sample rate. The quantizer and six tonal options are approximations.
struct XGLoFi {
    private let rate: Double
    private var remaining = 0.0, period = 0.0
    private var steps = 1.0, gain = 1.0
    private var stereo = true, emphasis = false, cut = false, first = false, second = false
    private var boost = StereoSection(), lp = StereoSection()
    private var a = StereoSection(), b = StereoSection()
    private var held = SIMD2<Double>.zero

    init(_ rate: Double) { self.rate = rate }

    mutating func clear() {
        remaining = 0
        held = .zero
        boost.clear()
        lp.clear()
        a.clear()
        b.clear()
    }

    var drained: Bool {
        held == .zero && boost.drained && lp.drained && a.drained && b.drained
    }

    mutating func configure(_ p: XGProgram, _ corners: FilterCorners) {
        period = max(44_100, rate * Double(p[1] + 1))
        remaining = min(remaining, period)
        stereo = p[15] == 1
        let precision = 4 + 11 * Double(p[2] - 1) / 126 - 0.5 * Double(p[7])
        steps = exp2(precision)
        gain = exp2(Double(p[3] - 6) * (3.321928094887362 / 20)) / steps
        emphasis = p[8] == 1
        boost = emphasis ? StereoSection(.highShelf, corner: corners[39], gain: 6) : StereoSection()
        cut = p[4] < 60
        lp = cut ? StereoSection(.lowPass, corner: corners[p[4]], q: Double(p[6]) * 0.1) : StereoSection()
        first = p[5] != 0
        second = (2...4).contains(p[5])
        b = StereoSection()
        switch p[5] {
        case 1: a = StereoSection(.lowShelf, corner: corners[17], gain: 8)
        case 2:
            a = StereoSection(.highPass, corner: corners[20])
            b = StereoSection(.lowPass, corner: corners[46])
        case 3:
            a = StereoSection(.highPass, corner: corners[24])
            b = StereoSection(.lowPass, corner: corners[44])
        case 4:
            a = StereoSection(.highPass, corner: corners[8])
            b = StereoSection(.highShelf, corner: corners[40], gain: 3)
        case 5: a = StereoSection(.lowPass, corner: corners[39])
        default: a = StereoSection()
        }
    }

    mutating func process(_ pair: SIMD2<Double>) -> SIMD2<Double> {
        var x = stereo ? pair : .init(repeating: 0.5 * (pair.x + pair.y))
        if emphasis { x = boost.step(x) }
        if cut { x = lp.step(x) }
        if remaining <= 0 {
            remaining += period
            held = SIMD2((x.x * steps).rounded(), (x.y * steps).rounded()) * gain
        }
        remaining -= 44_100
        var y = held
        if first { y = a.step(y) }
        if second { y = b.step(y) }
        return y
    }
}
