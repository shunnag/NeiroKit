// SPDX-License-Identifier: MIT

// Compare an entire render request against independent one-sample ticks.
// Change both oscillators while a key is held. Include XG amplitude depth,
// which applies after the SF2 gain ceiling, and independent pitch changes.
enum CombinedLFOChecks {
    static func run(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        let tables = Tables.shared!
        let source = tone.pointee.regions[0]
        let layer = try! storage.make(1) { source }
        let pcm = try! storage.allocate(Float.self, count: source.length)
        bank.decode(start: source.poolOffset, count: source.length, into: pcm)
        let scratch = try! storage.allocate(Float.self, count: Resampler.scratchCount)
        let output = try! storage.allocate(Float.self, count: 66) + 1
        var checked = 0, changing = 0, limited = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000, 384_000] {
            for k in 0..<128 {
                var zone = source
                if k & 1 != 0 { zone.pcm = UnsafePointer(pcm) }
                zone.loopBegin = 28
                zone.loopEnd = k & 2 == 0 ? 47 : 251
                zone.gen[.modes] = 1
                zone.gen[.filterCutoff] = k & 4 == 0 ? 9_200 : 13_500
                zone.gen[.vibLFODelay] = k & 8 == 0 ? -32_768 : -12_000
                zone.gen[.modLFODelay] = k & 8 == 0 ? -12_000 : -32_768
                zone.gen[.vibLFOFrequency] = 841
                zone.gen[.modLFOFrequency] = 1_920
                zone.gen[.vibLFOPitch] = 75
                zone.gen[.modLFOVolume] = [330, -260, 0, 82][(k >> 4) & 3]
                zone.gen[.modEnvPitch] = k & 64 == 0 ? 0 : -90
                zone.gen[.modDelay] = -32_768
                zone.gen[.modAttack] = -32_768
                zone.gen[.modHold] = -32_768
                zone.gen[.modDecay] = -32_768
                zone.gen[.modSustain] = 211
                zone.gen[.modRelease] = -3_000
                zone.gen[.volDelay] = k & 8 == 0 ? -32_768 : -12_000
                zone.gen[.volRelease] = -3_000
                layer.pointee = zone

                var ch = Channel()
                ch.xgPart = true
                if k & 32 != 0 { ch.xgControls.set(5, 95) }
                ch.cc[1] = 107
                let key = 49 + k % 31
                var a = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                a.start(ch, tone: tone, layer: layer, part: 0, key: key, sampleKey: key,
                        velocity: 127, serial: 1, rate: rate)
                precondition(a.hasVolumeLFO && a.pitchVibrato != 0)
                var b = a
                for block in 0..<54 where a.region != nil {
                    if block == 7 || block == 17 || block == 27 || block == 37 {
                        // Disable and restore the XG route. Introduce a
                        // filter LFO for ten blocks to test the fallback.
                        ch.cc[1] = block == 7 ? 0 : 91
                        ch[.vibratoRate] = block == 17 ? -12 : 7
                        ch.xgControls.set(4, block == 27 ? 33 : 0)
                        ch.bend = 8_192 - block * 42
                        a.update(ch, rate, initial: false)
                        b.update(ch, rate, initial: false)
                    }
                    if block == 45 {
                        a.off(ch.xgPitch, rate)
                        b.off(ch.xgPitch, rate)
                    }
                    let frames = [1, 16, 17, 31, 32, 33, 63, 64][(k + block) & 7]
                    output[-1] = 12
                    output[frames] = 34
                    let before = b.modGain
                    let written = a.render(bank, rate, output, frames, scratch: scratch)
                    var i = 0
                    while i < frames && b.region != nil {
                        let sample = b.tick(bank, rate)
                        precondition(i < written && sample.bitPattern == output[i].bitPattern,
                                     "Vibrato and tremolo mismatch \(rate) \(k) \(block) \(i)")
                        i += 1
                    }
                    precondition(written == i && output[-1] == 12 && output[frames] == 34)
                    precondition(a.age == b.age && a.position == b.position && a.stride == b.stride)
                    precondition(a.modGain == b.modGain && a.lfoCeiling == b.lfoCeiling)
                    precondition(a.volume.level == b.volume.level && a.modulation.level == b.modulation.level)
                    precondition((a.region == nil) == (b.region == nil))
                    checked += i
                    if before != b.modGain { changing += 1 }
                    if b.lfoCeiling < 1 { limited += 1 }
                }
            }
        }
        precondition(checked > 900_000 && changing > 5_000 && limited > 500)
        print("Verified \(checked) samples with vibrato and tremolo, \(changing) gain changes and \(limited) limited blocks")
    }
}
