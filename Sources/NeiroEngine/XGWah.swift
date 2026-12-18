// SPDX-License-Identifier: MIT
import Darwin

// XG Format 1.35 p. 39, MU100 Sound List pp. 17-19. The second
// touch program and the overdrive version expose a release time.
// LSB 01 has just a drive knob after touch wah 1.
extension XGProgram {
    var touch: Bool { msb == 0x52 }
    var driveEQ: Bool { touch ? lsb == 2 || lsb == 8 : lsb == 1 || lsb == 2 }

    mutating func selectWah() {
        switch (msb, lsb) {
        case (0x4e, 0): values = SIMD16(70, 56, 39, 25, 0, 28, 66, 46, 64, 127, 0, 0, 0, 0, 0, 0)
        case (0x4e, 1): values = SIMD16(40, 73, 26, 29, 0, 28, 66, 46, 64, 127, 30, 72, 74, 53, 48, 0)
        case (0x4e, _): values = SIMD16(48, 64, 32, 23, 0, 28, 66, 46, 64, 127, 29, 68, 72, 45, 55, 0)
        case (0x52, 0...1):
            values = SIMD16(36, 0, 30, 0, 0, 28, 66, 46, 64, 127, lsb == 0 ? 0 : 30, 0, 0, 0, 0, 0)
        case (0x52, 2): values = SIMD16(45, 18, 28, 0, 0, 28, 66, 46, 64, 127, 29, 68, 72, 45, 55, 64)
        default: values = SIMD16(68, 18, 60, 0, 0, 28, 66, 46, 64, 127, 0, 72, 74, 53, 57, 64)
        }
    }

    func acceptsWah(_ id: Int, _ value: Int) -> Bool {
        if id == (touch ? 3 : 4) { return (10...120).contains(value) }
        switch id {
        case 1...3, 11: return value <= 127
        case 6: return (4...40).contains(value)
        case 7, 9: return (52...76).contains(value)
        case 8: return (28...58).contains(value)
        case 10: return (1...127).contains(value)
        case 12...13: return driveEQ && (52...76).contains(value)
        case 14: return driveEQ && (34...60).contains(value)
        case 15: return driveEQ && value <= 127
        case 16: return touch && driveEQ && (52...67).contains(value)
        default: return false
        }
    }
}

// One follower for both input channels. Sweeping the prewarped cutoff
// table avoids a transcendental in the sample loop. A moving band-pass
// remains stable at high Q even near the sample-rate limit.
struct XGTouch {
    private var sensitivity = 0.0, q = 1.0, compensation = 1.0
    private var attack = 0.0, release = 0.0, level = 0.0
    private var s1 = SIMD2<Double>.zero, s2 = SIMD2<Double>.zero
    var offset = 0

    mutating func configure(_ sense: Int, _ offset: Int, _ resonance: Int, _ time: Int, _ curves: XGCurves) {
        self.offset = offset
        sensitivity = exp2(Double(sense) * 7 / 127) - 1
        attack = curves.attack[1]
        release = curves.release[time]
        q = 10 / Double(resonance)
        compensation = sqrt(q)
    }

    mutating func clear() {
        s1 = .zero
        s2 = .zero
        level = 0
    }

    var drained: Bool {
        level < 1e-8 && max(abs(s1.x), abs(s1.y)) < 1e-70 && max(abs(s2.x), abs(s2.y)) < 1e-70
    }

    mutating func process(_ pair: SIMD2<Double>, _ curves: XGCurves) -> SIMD2<Double> {
        let sample = 0.5 * abs(pair.x + pair.y)
        level = level.addingProduct(sample - level, sample > level ? attack : release)
        let rise = level * sensitivity
        let sweep = min(127, Double(offset) + 127 * rise / (1 + rise))
        let lo = Int(sweep)
        let a = curves.sweep[lo].y
        let b = curves.sweep[min(127, lo + 1)].y
        let g = a.addingProduct(b - a, sweep - Double(lo))
        let band = (s1 + (pair - s2) * g) / (1 + g * (g + q))
        s1 = band * 2 - s1
        s2 += band * (2 * g)
        return band * compensation
    }
}

// The guitar stage shared by compound programs. Its EQ applies to the
// distorted branch and is independent of the shelves before a wah.
struct XGDriveStage {
    private var drive = DriveCurve()
    private var low = StereoSection(), mid = StereoSection(), cabinet = StereoSection()
    private var useLow = false, useMid = false, cut = false
    private var amount = 1.0, edge = 0.0, level = 1.0

    mutating func configure(_ corners: FilterCorners, drive: Int, soft: Bool,
                            bass: Int = 64, presence: Int = 64, lpf: Int = 60, volume: Int = 64) {
        amount = exp2(Double(drive) * 5 / 127)
        edge = soft ? 0.1 : 0.82
        level = Double(volume) / 64 / sqrt(amount)
        useLow = bass != 64
        useMid = presence != 64
        cut = lpf < 60
        low = useLow ? StereoSection(.lowShelf, corner: corners[soft ? 24 : 20], gain: bass - 64) : StereoSection()
        mid = useMid ? StereoSection(.peak, corner: corners[soft ? 41 : 43], gain: presence - 64, q: 1) : StereoSection()
        cabinet = cut ? StereoSection(.lowPass, corner: corners[lpf]) : StereoSection()
    }

    var drained: Bool { drive.drained && low.drained && mid.drained && cabinet.drained }

    mutating func clear() {
        drive = DriveCurve()
        low.clear()
        mid.clear()
        cabinet.clear()
    }

    mutating func process(_ pair: SIMD2<Double>) -> SIMD2<Double> {
        let x = drive.sample((pair.x + pair.y) * (0.5 * amount), edge: edge)
        var signal = SIMD2(repeating: x)
        if useLow { signal = low.step(signal) }
        if useMid { signal = mid.step(signal) }
        if cut { signal = cabinet.step(signal) }
        return signal * level
    }
}
