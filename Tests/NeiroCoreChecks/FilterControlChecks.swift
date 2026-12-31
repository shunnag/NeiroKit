// SPDX-License-Identifier: MIT

// Compare actual filter state and PCM to a full zone update. In particular,
// a second edit at the same frame must not reset the filter by temporarily
// entering bypass. All sample offsets within a control period are covered.
enum FilterControlChecks {
    static func run(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        let layer = try! storage.make(1) { tone.pointee.regions[0] }
        let tables = Tables.shared!
        var tested = 0, bypassed = 0
        for variant in 0..<8 {
            var r = tone.pointee.regions[0]
            r.gen[.modes] = 1
            r.loopBegin = 0
            r.loopEnd = r.length
            r.gen[.filterCutoff] = 10_000
            r.gen[.filterQ] = 0
            r.gen[.volDelay] = -32768
            r.gen[.volAttack] = -32768
            r.gen[.volRelease] = -1200
            r.gen[.modDelay] = -32768
            r.gen[.modAttack] = -7200
            r.gen[.modRelease] = -2400
            r.gen[.modEnvFilter] = variant & 1 == 0 ? 0 : -1400
            r.gen[.modEnvPitch] = variant == 2 ? -83 : 0
            r.gen[.modLFOFilter] = variant == 3 ? 450 : 0
            r.gen[.modLFODelay] = -32768
            r.gen[.modLFOVolume] = variant == 4 ? 61 : 0
            r.filterVelocityLimit = variant == 5 ? 63 : 127
            layer.pointee = r
            for phase in 0..<16 {
                for rate in [48_000.0, 96_000.0] {
                    var channel = Channel()
                    var voice = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                    voice.start(channel, tone: tone, layer: layer, part: 0, key: 69, sampleKey: 69,
                                velocity: phase & 1 == 0 ? 63 : 96, serial: 1, rate: rate)
                    if variant == 6 {
                        voice.drumKey.cutoff = 11
                        voice.drumKey.resonance = -4
                        voice.drumKey.velocityCutoff = -7
                        voice.drumVelocity = 107
                        voice.userEdits[Modify.brightness.rawValue] = 8
                        voice.update(channel, rate, initial: false)
                    }
                    var full = voice
                    func update(_ mask: UInt8 = ControlChanges.tone) {
                        voice.update(channel, rate, initial: false, fields: mask)
                        full.update(channel, rate, initial: false)
                        precondition(voice.cutoff == full.cutoff && voice.q == full.q && voice.gain == full.gain)
                    }
                    func render(_ count: Int, silent: Bool = false) {
                        for _ in 0..<count {
                            let a = voice.tick(bank, rate, audible: !silent)
                            let b = full.tick(bank, rate, audible: !silent)
                            precondition(a.isFinite && a.bitPattern == b.bitPattern)
                            precondition(voice.region != nil && voice.position == full.position)
                            precondition(voice.controlCutoff == full.controlCutoff)
                            precondition(voice.filter.bypass == full.filter.bypass && voice.filter.y1 == full.filter.y1)
                        }
                    }
                    render(64 + phase)
                    precondition(!voice.filter.bypass)
                    let history = voice.filter.y1
                    channel[.brightness] = 63
                    update()
                    channel[.brightness] = -11
                    update()
                    precondition(voice.filter.y1 == history)
                    render(31)
                    channel[.brightness] = 63
                    update()
                    render(1)
                    if voice.filter.bypass { bypassed += 1 }
                    channel[.resonance] = 48
                    update()
                    channel.bend = 11_219
                    update(ControlChanges.pitch)
                    channel[.brightness] = -27
                    update()
                    render(17)
                    channel.cc[67] = 127
                    update(ControlChanges.tone | ControlChanges.level)
                    channel.cc[11] = 89
                    update(ControlChanges.level)
                    render(49)
                    channel.cc[67] = 63
                    update(ControlChanges.tone | ControlChanges.level)
                    if variant == 7 {
                        render(33, silent: true)
                        voice.fadeLength = 96
                        full.fadeLength = 96
                        channel[.resonance] = 0
                        update()
                    }
                    render(2_048)
                    channel[.brightness] = 7
                    update()
                    voice.off(channel, rate)
                    full.off(channel, rate)
                    render(77)
                    channel[.resonance] = 54
                    update()
                    render(96)
                    tested += 1
                }
            }
        }
        precondition(tested == 256 && bypassed > 0)
        print("Verified \(tested) filter transitions against full zone updates")
    }
}
