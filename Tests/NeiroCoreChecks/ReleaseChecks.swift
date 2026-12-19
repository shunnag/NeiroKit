// SPDX-License-Identifier: MIT
// Exercise generator 30 without any bank or audio-device dependency.
enum ReleaseChecks {
    static func run() {
        var cases = 0
        let counts = [0, 1, 2, 47, 128, 8192, 44_100, 48_000, 96_000, 384_000, 39_000_000]
        for full in counts {
            for start: Float in [0, 0.000_01, 0.125, 0.333_33, 0.5, 0.63, 0.875, 1] {
                var env = Envelope()
                env.stage = .sustain
                env.level = start
                env.releaseFrames = full
                env.finish()
                let frames = Int((Double(full) * Double(start)).rounded(.up))
                precondition(env.remaining == frames)
                if frames == 0 {
                    precondition(env.stage == .done && env.next() == 0)
                    continue
                }
                var cursor = 0
                for i in [0, 1, frames/4, frames/2, frames-2, frames-1] where i >= cursor && i < frames {
                    let skip = i - cursor
                    var fast = env
                    if skip > 0 { fast.commitModulation(skip, -1) }
                    env.move(skip)
                    precondition(fast.level.bitPattern == env.level.bitPattern && fast.remaining == env.remaining)
                    let expected = Double(start) - Double(i) / Double(full)
                    let value = env.next()
                    precondition(abs(Double(value) - expected) <= 2e-7 && value >= 0)
                    cursor = i + 1
                    env.finish()
                    precondition(env.remaining == frames - cursor)
                    cases += 1
                }
                precondition(env.level == 0 && env.next() == 0 && env.stage == .done)
            }
            var volume = Envelope()
            volume.isVolume = true
            volume.stage = .sustain
            volume.level = 0.125
            volume.releaseFrames = full
            volume.finish()
            precondition(volume.remaining == full)
            if full > 0 { precondition(volume.next() == 0.125) }
        }
        precondition(cases > 300)
        print("Verified \(cases) modulation release positions and unchanged volume durations")
    }
}
