// SPDX-License-Identifier: MIT
// Run as part of the standalone Swift engine checks, without a user's SF2.
enum FilterEnvelopeChecks {
    static func run(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        let tables = Tables.shared!
        let layer = try! storage.make(1) { tone.pointee.regions[0] }
        let pcm = try! storage.allocate(Float.self, count: 1_024)
        for i in 0..<1_024 { pcm[i] = Float((i * 419 % 1009) - 504) / 505 }
        let scratch = try! storage.allocate(Float.self, count: Resampler.scratchCount)
        let out = try! storage.allocate(Float.self, count: 66) + 1
        var count = 0, transitions = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000, 384_000] {
            for variant in 0..<128 {
                var r = tone.pointee.regions[0]
                r.begin = variant & 1 == 0 ? 0 : 0x7fff0000
                r.end = r.begin + 1024
                r.loopBegin = r.begin + 12
                r.loopEnd = r.begin + (variant & 2 == 0 ? 900 : 153)
                r.pcm = UnsafePointer(pcm)
                r.gen[.modes] = 1
                r.gen[.filterCutoff] = variant & 4 == 0 ? 8_400 : 13_500
                r.gen[.filterQ] = variant & 8 == 0 ? 0 : Float(variant * 5)
                r.gen[.modEnvFilter] = variant & 16 == 0 ? -6_400 : 6_400
                r.gen[.modEnvPitch] = variant % 9 == 1 ? 30 : 0
                r.gen[.volDelay] = -32_768
                r.gen[.volAttack] = -9_000
                r.gen[.volHold] = -12_000
                r.gen[.volDecay] = -6_000
                r.gen[.volSustain] = 166
                r.gen[.volRelease] = -4_000
                r.gen[.modDelay] = -32_768
                r.gen[.modAttack] = variant & 32 == 0 ? -8_000 : -32_768
                r.gen[.modHold] = -10_000
                r.gen[.modDecay] = -6_000
                r.gen[.modSustain] = 503
                r.gen[.modRelease] = -5_000
                layer.pointee = r
                let key = 45 + variant % 37
                var channel = Channel()
                var a = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                a.start(channel, tone: tone, layer: layer, part: 0, key: key, sampleKey: key,
                        velocity: 120, serial: 1, rate: rate)
                var b = a
                for block in 0..<40 where a.region != nil {
                    if block == 9 || block == 16 || block == 19 {
                        channel.bend = 8_192 - block * 61
                        channel[.resonance] = block == 9 ? 14 : 0
                        channel[.brightness] = block == 16 ? -5 : 0
                        channel.cc[1] = block == 16 ? 22 : 0
                        a.update(channel, rate, initial: false)
                        b.update(channel, rate, initial: false)
                    }
                    if block == 20 && variant & 64 != 0 {
                        a.advance(37, rate)
                        b.advance(37, rate)
                    }
                    if block == 28 {
                        a.off(channel.xgPitch, rate)
                        b.off(channel.xgPitch, rate)
                    }
                    let frames = [64, 31, 63, 1, 48, 17, 9, 64][(block + variant) & 7]
                    out[-1] = 3
                    out[frames] = 4
                    let n = a.render(bank, rate, out, frames, scratch: scratch)
                    var i = 0
                    while i < frames && b.region != nil {
                        // Force a complete control and coefficient update at
                        // the same ticks as a voice with a moving envelope.
                        if b.age & 15 == 0 { b.dirtied = true }
                        if b.dirtied { b.filter.previousQ = -1 }
                        let bypass = b.filter.bypass
                        let sample = b.tick(bank, rate)
                        if bypass != b.filter.bypass { transitions += 1 }
                        precondition(sample.bitPattern == out[i].bitPattern,
                                     "Envelope mismatch at \(rate) \(variant) \(block) \(i)")
                        i += 1
                    }
                    precondition(i == n && out[-1] == 3 && out[frames] == 4)
                    precondition(a.position == b.position && a.age == b.age)
                    precondition(a.volume.level == b.volume.level && a.modulation.level == b.modulation.level)
                    precondition(a.filter.x1 == b.filter.x1 && a.filter.x2 == b.filter.x2)
                    precondition(a.filter.y1 == b.filter.y1 && a.filter.y2 == b.filter.y2)
                    count += n
                }
            }
        }
        precondition(count > 700_000 && transitions > 100)
        print("Verified \(count) filter envelope samples and \(transitions) bypass transitions")
    }
}
