// SPDX-License-Identifier: MIT
import Darwin

// A mono overdrive/distortion unit. Programs with two independent
// inputs need independent antialiasing and speaker state.
struct GSDrive {
    typealias Pair = SIMD2<Double>
    private var clip = DriveCurve()
    private var drive = 1.0, level = 1.0, edge = 0.0
    private var cabinet = StereoSection(), speaker = StereoSection()
    private var model: UInt8 = 0, enabled = false

    mutating func configure(_ amount: UInt8, hard: Bool, model: UInt8, enabled: Bool,
                            _ gs: GSCurves, reset: Bool) {
        drive = exp2(Double(amount) * (hard ? 7 : 6) / 127)
        level = sqrt(drive)
        edge = hard ? 1 : 0.1
        if reset || model != self.model || enabled != self.enabled {
            self.model = model
            self.enabled = enabled
            cabinet = StereoSection(.highPass, corner: gs.amp(model, high: false), q: 0.88)
            speaker = StereoSection(.lowPass, corner: gs.amp(model, high: true), q: 0.8)
        }
    }

    var drained: Bool { clip.drained && speaker.drained && cabinet.drained }

    mutating func clear() {
        clip = DriveCurve()
        speaker.clear()
        cabinet.clear()
    }

    mutating func process(_ mono: Double) -> Pair {
        let x = Pair(repeating: clip.sample(mono * drive, edge: edge) / level)
        return enabled ? speaker.step(cabinet.step(x)) : x
    }
}
