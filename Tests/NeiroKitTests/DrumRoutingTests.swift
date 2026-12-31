// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func gsKit(_ pc: Int, _ name: String, first: Int = 27, skipping: Set<Int> = []) -> Fixture.Patch {
    let zones = (first...87).filter { !skipping.contains($0) }.map { n in
        Fixture.Zone(generators: [(43, n * 257), (41, 0)])
    }
    return Fixture.Patch(name: name, bank: 128, program: pc, zones: zones)
}

private func kitFont(_ extra: [Fixture.Patch] = [], first: Int = 27) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, gsKit(0, "Standard", first: first), gsKit(16, "Power"), gsKit(24, "Electronic"),
        gsKit(25, "TR-808", skipping: [65, 66]), gsKit(32, "Jazz"),
        gsKit(40, "Brush"), gsKit(48, "Orchestra Kit"), Wire.patch(0, 119, "Reverse Cymbal")
    ] + extra))
}

private let kit = SoundFontAddress(bank: 128, program: 0)
private let brush = SoundFontAddress(bank: 128, program: 40)

@Test func drumRouterDistinguishesGSAndXGLayouts() throws {
    let font = try kitFont()
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: profile))
        s.send(Wire.select(127, 0, 0))
        #expect(s.selection()?.target == kit)
        #expect(s.selection()?.resolution == .fallback)
        let expected: [UInt8: UInt8] = [13:86, 14:87, 15:27, 16:28, 17:29, 18:30,
            20:32, 21:33, 22:34, 25:38, 26:40, 27:39, 28:40, 29:38, 30:85, 31:38, 32:31, 33:35, 34:37]
        for key: UInt8 in 13...34 {
            let target = s.noteTarget(key: key, velocity: 98)
            #expect(target?.key == expected[key])
            if let target { #expect(target.preset == ((25...28).contains(key) ? brush : kit)) }
        }
        for key: UInt8 in 35...84 { #expect(s.noteTarget(key: key, velocity: 98)?.key == key) }
        s.send([0xc0, 25])
        #expect(s.noteTarget(key: 28, velocity: 98)?.preset == .init(bank: 0, program: 119))
        #expect(s.noteTarget(key: 30, velocity: 98)?.key == 27)
        #expect(s.noteTarget(key: 65, velocity: 98)?.preset == kit)
        #expect(s.noteTarget(key: 67, velocity: 98)?.preset == .init(bank: 128, program: 25))
        s.send([0xc0, 48])
        #expect(s.noteTarget(key: 49, velocity: 98)?.key == 59)
        #expect(s.noteTarget(key: 50, velocity: 98)?.preset == .init(bank: 128, program: 32))
        #expect(s.noteTarget(key: 42, velocity: 98)?.preset == kit)
        #expect(s.noteTarget(key: 38, velocity: 98)?.preset == .init(bank: 128, program: 48))
    }
    let extended = try Synthesizer(soundFont: kitFont(first: 22), configuration: .init(profile: .xg))
    for (key, target): (UInt8, UInt8) in [(19, 26), (23, 22), (24, 23), (29, 25)] {
        #expect(extended.noteTarget(key: key, velocity: 90, channel: 9)?.key == target)
    }
}

@Test func drumRouterRespectsNativeBanksDirectSelectionsAndCustomRules() throws {
    let full = try kitFont([Wire.patch(16256, 0, "Dedicated")])
    let alias = try kitFont([Wire.patch(128, 100, "XG Kit")])
    let low = try kitFont(first: 13)
    let custom = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard remix")]))
    for bank in [full, alias, low, custom] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
        #expect(s.noteTarget(key: 33, velocity: 96, channel: 9)?.key == 33)
    }
    let bank = try kitFont()
    let s = try Synthesizer(soundFont: bank)
    for profile in [MIDIProfile.gm, .sc55, .sc88, .sc88Pro] {
        try s.configure(.init(profile: profile))
        #expect(s.noteTarget(key: 33, velocity: 96, channel: 9)?.key == 33)
    }
    try s.configure(.init(profile: .xg, mappings: [.init(map: .xg, kind: .drum, program: 0, target: kit)]))
    #expect(s.noteTarget(key: 33, velocity: 96, channel: 9)?.key == 33)
    try s.configure(.init(profile: .xg))
    #expect(s.noteTarget(key: 33, velocity: 96, channel: 9)?.key == 35)
    #expect(s.select(bank: 128, program: 0, channel: 9))
    #expect(s.noteTarget(key: 33, velocity: 96, channel: 9)?.key == 33)
}

@Test func drumRouterFollowsEditedReceiverAndSurvivesPreparation() throws {
    let font = try kitFont()
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.xgOn),
        .init(time: 0, bytes: Wire.xg([8, 9, 4, 0])),
        .init(time: 0, bytes: [0x90, 25, 102]),
        .init(time: 0.02, bytes: [0x80, 25, 0])
    ], duration: 0.05)
    #expect(try font.requiredPresets(for: file).contains(brush))
    let prepared = try font.preparing(for: file)
    let s = try Synthesizer(soundFont: prepared)
    s.send(Wire.xgOn + [0xc9, 126])
    #expect(s.selection(channel: 9)?.resolution == .retained)
    let state = try s.snapshot()
    s.send(Wire.gm)
    try s.restore(state)
    #expect(s.noteTarget(key: 25, velocity: 100, channel: 9)?.preset == brush)
    let bare = try Synthesizer(soundFont: font.preparing([kit]), configuration: .init(profile: .xg))
    #expect(bare.noteTarget(key: 25, velocity: 100, channel: 9) == nil)
}

@Test func snareRollKeepsOnsetStopsOnReleaseAndMatchesEveryBlockSize() throws {
    let font = try kitFont()
    let short = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard")],
                                             zones: [.init(generators: [(54, 0), (53, 0)])]))
    for bank in [font, short, try font.preparing([kit])] {
        for rate in [8_000, 44_100, 48_000, 96_000] {
            let config = MIDIConfiguration(profile: .xg)
            let a = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 1, configuration: config)
            let b = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 1, configuration: config)
            a.send([0x99, 29, 112])
            b.send([0x99, 38, 112])
            let first = rate / 80
            let initial = a.render(frames: first)
            #expect(initial.contains { $0 != 0 })
            #expect(initial.elementsEqual(b.render(frames: first)))
            b.reset()
            b.send([0x99, 29, 112])
            _ = b.render(frames: first)
            let count = rate / 3
            let expected = a.render(frames: count)
            var actual: [Float] = []
            while actual.count < count * 2 {
                actual += b.render(frames: min(37, count - actual.count / 2))
            }
            #expect(expected.elementsEqual(actual))
            #expect(expected.suffix(rate / 6).contains { $0 != 0 })
            #expect(a.activeVoices == 1)
            a.send([0x89, 29, 0])
            _ = a.render(frames: rate / 4)
            #expect(a.activeVoices == 0)
            b.send([0x99, 42, 100, 0x89, 42, 0])
            _ = b.render(frames: rate / 4)
            #expect(b.activeVoices == 0)
        }
    }
}

@Test func drumRouterAppliesActiveDrumEditsToTheOriginalKitAndKey() throws {
    let s = try Synthesizer(soundFont: kitFont(), configuration: .init(profile: .xg))
    // Source key 25 on Standard is played by a different kit's key 38.
    s.send([0xb9, 91, 0, 0x99, 25, 110])
    #expect(s.render(frames: 512).contains { $0 != 0 })
    s.send(Wire.xg([0x30, 38, 2, 0]))
    #expect(s.render(frames: 512).contains { $0 != 0 })
    s.send(Wire.xg([0x30, 25, 2, 0]))
    #expect(s.render(frames: 512).allSatisfy { $0 == 0 })
    s.send(Wire.xg([0x30, 25, 2, 127]))
    #expect(s.render(frames: 512).contains { $0 != 0 })
    s.send([0x89, 25, 0])
    _ = s.render(frames: 2048)
    #expect(s.activeVoices == 0)
}

@Test func releasedSnareRollStopsContributingToInsertSendsAtTheSameFrame() throws {
    // A short, wet one-shot ends while a quieter send is still sounding.
    // The held roll must keep its slot in the gap between strokes. Once
    // released, each layer should leave the part at its own endpoint.
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard")], zones: [
        .init(generators: [(16, 800), (33, -32768), (34, -32768), (38, -3600), (58, 38), (53, 0)]),
        .init(generators: [(16, 100)] + Fixture.base + [(58, 38), (53, 1)])
    ]))
    let setup = Wire.xgOn + Wire.xg([3, 0, 0, 1, 0]) + Wire.xg([3, 0, 12, 9])
        + Wire.xg([3, 0, 11, 1]) + Wire.xg([8, 9, 0x11, 0])
    let playback: [UInt8] = [0xb9, 91, 0, 93, 0, 0x99, 29, 112]
    for font in [bank, try bank.preparing([kit])] {
        let synth = try Synthesizer(soundFont: font, sampleRate: 44_000, polyphony: 4)
        func response(_ size: Int) -> [Float] {
            synth.reset()
            synth.send(setup + playback)
            _ = synth.render(frames: 37)
            synth.send([0x89, 29, 0])
            var output = [Float]()
            while output.count < 8192 {
                output += synth.render(frames: min(size, 4096 - output.count / 2))
            }
            return output
        }
        let reference = response(1)
        #expect(reference.contains { abs($0) > 0.0001 })
        for count in [23, 64, 512] {
            let identical = response(count).elementsEqual(reference)
            #expect(identical, "Released roll differs at \(count) frames")
        }
    }
}

@Test func snareRollCannotRepeatWhenNoteOffIsDisabled() throws {
    let font = try kitFont()
    let disable = Wire.xg([0x30, 29, 9, 0])
    for during in [false, true] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
        if !during { s.send(disable) }
        s.send([0xb9, 91, 0, 0x99, 29, 112])
        #expect(s.render(frames: 128).contains { $0 != 0 })
        if during { s.send(disable) }
        _ = s.render(frames: 8192)
        #expect(s.activeVoices == 0)
    }
}

@Test func snareRollHonorsSeekTrimAndLayerOffsets() throws {
    let config = MIDIConfiguration(profile: .xg)
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard")],
        zones: [.init(generators: [(38, -7200), (54, 1), (53, 0)]),
                .init(generators: [(33, -9600), (38, -7200), (54, 1), (53, 1)])]))
    let ready = try bank.preparing([kit])
    for rate in [8_000, 44_100, 48_000, 96_000] {
        let ref = try Synthesizer(soundFont: ready, sampleRate: rate, configuration: config)
        let seek = try Synthesizer(soundFont: ready, sampleRate: rate, configuration: config)
        let low = try LiveInstrument(prepared: ready, sampleRate: Double(rate), trimDefaultDelay: true,
                                     configuration: config)
        for s in [ref, seek] { s.send([0xb9, 91, 0, 0x99, 29, 108]) }
        #expect(low.send(0xb9, 91, 0))
        #expect(low.send(0x99, 29, 108))
        let lead = Int((Double(rate) / 1024).rounded()), count = rate / 5
        let skip = (rate * 39) / 1000
        let audio = ref.render(frames: lead + count)
        #expect(ref.activeVoices == 2)
        var out = [Float](repeating: .nan, count: count * 2)
        out.withUnsafeMutableBufferPointer { low.render(into: $0) }
        #expect(out.elementsEqual(audio.dropFirst(lead * 2)))
        seek.advance(frames: skip)
        let rest = seek.render(frames: lead + count - skip)
        // By the next strike both layers have restarted their filters.
        #expect(rest.suffix(rate / 6).elementsEqual(audio.suffix(rate / 6)))
        #expect(rest.suffix(rate / 6).contains { $0 != 0 })
        seek.releaseNotes()
        seek.advance(frames: rate / 5)
        #expect(seek.activeVoices == 0)
    }
}

private func shortDrums(_ destination: Fixture.Patch? = nil) throws -> SoundFont {
    let gates = Fixture.Zone(generators: [
        (33, -32768), (34, -32768), (35, -32768), (38, -32768), (54, 0), (53, 0)
    ])
    return try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, gsKit(0, "Standard"), gsKit(40, "Brush")
    ] + [destination].compactMap { $0 }, zones: [gates]))
}

@Test func xgDrumReleasesFollowTheOriginalKeyForUnloopedSounds() throws {
    for font in [try shortDrums(), try shortDrums(Wire.patch(128, 100, "XG Kit")),
                 try shortDrums(Wire.patch(16256, 0, "Native"))] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
        for key: UInt8 in [13, 25, 26, 27, 28, 29, 33, 38, 42, 49, 70, 71, 72, 73, 74, 81, 84] {
            s.send([0xb9, 91, 0, 0x99, key, 121])
            #expect(s.render(frames: 8).contains { $0 != 0 })
            s.send([0x89, key, 0])
            let tail = s.render(frames: 12)
            let gated = [26, 28, 29, 71, 72, 74].contains(key)
            #expect(tail.contains { $0 != 0 } == !gated)
            #expect(s.activeVoices == (gated ? 0 : 1))
            _ = s.render(frames: 4000)
            #expect(s.activeVoices == 0)
        }
    }
}

@Test func xgDrumNoteOffOverridesPersistAndResetWithTheSetup() throws {
    let bank = try shortDrums()
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    func hit(_ on: UInt8, _ off: UInt8, expected: Int) {
        s.send([on, 38, 120])
        _ = s.render(frames: 8)
        s.send([off, 38, 0])
        _ = s.render(frames: 16)
        #expect(s.activeVoices == expected)
        _ = s.render(frames: 2048)
    }
    hit(0x99, 0x89, expected: 1)
    s.send(Wire.xg([0x30, 38, 9, 1]))
    hit(0x99, 0x89, expected: 0)
    let saved = try s.snapshot()
    s.send(Wire.xg([0, 0, 0x7d, 0]))
    hit(0x99, 0x89, expected: 1)
    try s.restore(saved)
    #expect(try s.snapshot() == saved)
    hit(0x99, 0x89, expected: 0)
    s.send(Wire.xg([0x30, 38, 9, 0]))
    hit(0x99, 0x89, expected: 1)
    // Edit DrumS2 while unassigned, then attach part 1 to it.
    s.send(Wire.xg([0x31, 38, 9, 1]))
    let pending = try s.snapshot()
    s.reset()
    try s.restore(pending)
    s.send(Wire.xg([8, 0, 7, 3]))
    hit(0x90, 0x80, expected: 0)
    hit(0x99, 0x89, expected: 1)
}

@Test func xgDrumGroupsAreEditableAndLoopsDoNotLatch() throws {
    let s = try Synthesizer(soundFont: kitFont(), configuration: .init(profile: .xg))
    for (a, b): (UInt8, UInt8) in [(42, 44), (46, 42), (80, 81), (14, 13), (18, 17)] {
        s.reset()
        s.send([0x99, a, 111])
        _ = s.render(frames: 50)
        s.send([0x99, b, 115])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 1)
        s.send([0x89, b, 0])
        _ = s.render(frames: 1200)
        #expect(s.activeVoices == 0)
        s.send(Wire.xg([0x30, b, 3, 0]) + [0x99, a, 111, b, 115])
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 2)
    }
}

@Test func xgDrumDirectCustomAndLiteKeepTheirOwnNoteOffBehavior() throws {
    let bank = try shortDrums()
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended, .gm, .sc88Pro] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        if profile == .xg { #expect(s.select(bank: 128, program: 0, channel: 9)) }
        s.send([0x99, 38, 96])
        _ = s.render(frames: 12)
        s.send([0x89, 38, 0])
        _ = s.render(frames: 8)
        #expect(s.activeVoices == 0)
    }
    let override = MIDIConfiguration(profile: .xg, mappings: [
        .init(map: .xg, kind: .drum, program: 0, target: kit)
    ])
    let s = try Synthesizer(soundFont: bank, configuration: override)
    s.send([0x99, 38, 96])
    _ = s.render(frames: 12)
    s.send([0x89, 38, 0])
    _ = s.render(frames: 8)
    #expect(s.activeVoices == 0)
}

@Test func xgDrumMixedLayersReleaseOnlyTheLoopAndKeepTheNaturalStrike() throws {
    let gate: [Fixture.Generator] = [(33, -32768), (34, -32768), (38, -32768)]
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard")], zones: [
        .init(generators: gate + [(54, 0), (53, 0)]),
        .init(generators: gate + [(54, 1), (53, 1)])
    ]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send([0xb9, 91, 0, 0x99, 38, 117])
    _ = s.render(frames: 16)
    #expect(s.activeVoices == 2)
    s.send([0x89, 38, 0])
    #expect(s.render(frames: 64).contains { $0 != 0 })
    #expect(s.activeVoices == 1)
    _ = s.render(frames: 2048)
    #expect(s.activeVoices == 0)
}

@Test func drumRouterUsesNamedAuxiliaryPatchesForAbsentGSKeys() throws {
    let finger = SoundFontAddress(bank: 24, program: 115)
    let beep = SoundFontAddress(bank: 11, program: 124)
    let ethnic = SoundFontAddress(bank: 128, program: 49)
    let patches = [Wire.patch(24, 115, "024:115 Finger Snaps"), Wire.patch(11, 124, "MC-500 Beep"),
                   gsKit(49, "Ethnic", first: 25)]
    let font = try kitFont(patches)
    let midi = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.xgOn),
        .init(time: 0, bytes: [0x99, 19, 80]),
        .init(time: 0.01, bytes: [0x99, 23, 100])
    ], duration: 0.05)
    let needed = try font.requiredPresets(for: midi)
    #expect(needed.contains(finger))
    #expect(needed.contains(beep))
    #expect(!needed.contains(ethnic))
    for source in [font, try font.preparing(for: midi)] {
        let s = try Synthesizer(soundFont: source, configuration: .init(profile: .xg))
        #expect(s.noteTarget(key: 19, velocity: 99, channel: 9)?.preset == finger)
        for n: UInt8 in [23, 24] {
            #expect(s.noteTarget(key: n, velocity: 96, channel: 9)?.preset == beep)
        }
        for n: UInt8 in [0, 12, 85, 86, 87, 90, 91, 127] {
            #expect(s.noteTarget(key: n, velocity: 88, channel: 9) == nil)
        }
    }
    let ext = try kitFont(patches, first: 22)
    let native = try Synthesizer(soundFont: ext, configuration: .init(profile: .xg))
    #expect(native.noteTarget(key: 19, velocity: 88, channel: 9)?.preset == kit)
    let other = try kitFont([Wire.patch(24, 115, "Clav"), Wire.patch(11, 124, "Noise"), patches[2]])
    let s = try Synthesizer(soundFont: other, configuration: .init(profile: .xg))
    #expect(s.noteTarget(key: 19, velocity: 90, channel: 9)?.preset == ethnic)
    #expect(s.noteTarget(key: 19, velocity: 90, channel: 9)?.key == 25)
    #expect(s.noteTarget(key: 23, velocity: 90, channel: 9) == nil)
}

@Test func xgElectronicAndAnalogUseScratchesInsteadOfGSCuicas() throws {
    let font = try kitFont()
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        for bank in [font, try font.preparing([kit, .init(bank: 128, program: 24), .init(bank: 128, program: 25)])] {
            let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
            for pc: UInt8 in [24, 25] {
                s.send(Wire.select(127, 0, pc, channel: 9))
                #expect(s.selection(channel: 9)?.resolution == .fallback)
                for (key, mapped): (UInt8, UInt8) in [(17, 29), (18, 30), (77, 77), (78, 29), (79, 30), (80, 80)] {
                    let dest = try #require(s.noteTarget(key: key, velocity: 113, channel: 9))
                    #expect(dest.preset == .init(bank: 128, program: UInt16(pc)))
                    #expect(dest.key == mapped)
                    #expect(dest.velocity == 113)
                }
            }
            s.send([0xc9, 0])
            #expect(s.noteTarget(key: 78, velocity: 113, channel: 9)?.key == 78)
            #expect(s.noteTarget(key: 79, velocity: 113, channel: 9)?.key == 79)
        }
    }
}

@Test func xgScratchChokesFollowTheSelectedSetup() throws {
    let native = try kitFont([Wire.patch(16256, 24, "Electro"), Wire.patch(128, 104, "XG Analog")])
    for bank in [try kitFont(), native] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
        func pair(_ a: UInt8, _ b: UInt8, channel: UInt8 = 9, voices: Int) {
            s.send([0xb0 | channel, 120, 0, 0x90 | channel, a, 90, b, 105])
            _ = s.render(frames: 512)
            #expect(s.activeVoices == voices)
            s.send([0xb0 | channel, 120, 0])
        }
        for pc: UInt8 in [24, 25] {
            s.send(Wire.select(127, 0, pc, channel: 9))
            if s.selection(channel: 9)?.resolution != .fallback {
                #expect(s.noteTarget(key: 78, velocity: 100, channel: 9)?.key == 78)
                #expect(s.noteTarget(key: 79, velocity: 100, channel: 9)?.key == 79)
            }
            pair(78, 79, voices: 1)
            pair(17, 79, voices: 1)
            pair(78, 18, voices: 1)
            pair(77, 78, voices: 2)
            // Explicit group zero detaches 79 from the other scratches.
            s.send(Wire.xg([0x30, 79, 3, 0]))
            pair(17, 79, voices: 2)
            let saved = try s.snapshot()
            s.send(Wire.xg([0, 0, 0x7d, 0]))
            pair(17, 79, voices: 1)
            try s.restore(saved)
            #expect(try s.snapshot() == saved)
            pair(17, 79, voices: 2)
            s.send([0xc9, pc])
            pair(17, 79, voices: 1)
            s.send([0xc9, 0])
            pair(78, 79, voices: 2)
            s.send(Wire.select(127, 0, pc))
            pair(79, 17, channel: 0, voices: 1)
            s.reset()
            pair(78, 79, voices: 2)
        }
    }
}

@Test func xgScratchesKeepIndependentInputKeysAndRespectOverrides() throws {
    let bank = try kitFont()
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(127, 0, 25, channel: 9))
    s.send(Wire.xg([0x30, 79, 10, 0]))
    #expect(s.noteTarget(key: 79, velocity: 96, channel: 9) == nil)
    #expect(s.noteTarget(key: 18, velocity: 96, channel: 9)?.key == 30)
    s.send(Wire.xg([0x30, 79, 10, 1]) + [0x99, 79, 96])
    s.send([0x89, 30, 0, 18, 0])
    _ = s.render(frames: 4096)
    #expect(s.activeVoices == 1)
    s.send([0x89, 79, 0])
    _ = s.render(frames: 4096)
    #expect(s.activeVoices == 0)

    let rule = MIDIMapping(map: .xg, kind: .drum, program: 25, target: .init(bank: 128, program: 25))
    try s.configure(.init(profile: .xg, mappings: [rule]))
    s.send(Wire.select(127, 0, 25, channel: 9))
    #expect(s.noteTarget(key: 79, velocity: 96, channel: 9)?.key == 79)
    s.send([0x99, 78, 96, 79, 96])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    #expect(s.select(bank: 128, program: 25, channel: 9))
    #expect(s.noteTarget(key: 79, velocity: 96, channel: 9)?.key == 79)
    try s.configure(.init(profile: .sc88Pro))
    s.send([0xc9, 25])
    #expect(s.noteTarget(key: 79, velocity: 96, channel: 9)?.key == 79)
}

@Test func xgSFXReceiveNoteOffEvenWhenTheStandardDrumDoesNot() throws {
    // XG Format 1.26, Drum Default Data pp. 49–50. SFX1/SFX2 have
    // their own Receive Note Off values. Do not inherit Standard Kit.
    let keys = (39...84).map { n in Fixture.Zone(generators: [(43, n * 257), (41, 0)]) }
    let patch = Fixture.Patch(name: "GS SFX Set", bank: 128, program: 56, zones: keys)
    for font in [try shortDrums(Wire.patch(126, 1, "XG SFX")),
                 try shortDrums(Wire.patch(16128, 1, "SFX2")), try shortDrums(patch)] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
        s.send(Wire.select(126, 0, 1, channel: 9))
        for key: UInt8 in [37, 53, 69, 71, 72, 86] {
            for keep in [false, true] {
                if keep { s.send(Wire.xg([0x30, key, 9, 0])) }
                s.send([0xb9, 91, 0, 0x99, key, 116])
                #expect(s.render(frames: 8).contains { $0 != 0 })
                s.send([0x89, key, 0])
                _ = s.render(frames: 12)
                #expect(s.activeVoices == (keep ? 1 : 0))
                _ = s.render(frames: 4096)
                #expect(s.activeVoices == 0)
            }
            s.send([0xc9, 1])
        }
    }
}

@Test func xgAlternateDrumNamesUseDiscreteGMKeyRanges() throws {
    let font = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, gsKit(0, "Standard Kit 1"), gsKit(16, "Rock Kit"), gsKit(24, "Electro Kit"),
        gsKit(25, "Analog Kit"), gsKit(40, "Brush Kit")
    ]))
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: profile))
        for pc: UInt8 in [16, 24, 25] {
            s.send(Wire.select(127, 0, pc, channel: 9))
            let assigned = SoundFontAddress(bank: 128, program: UInt16(pc))
            #expect(s.selection(channel: 9)?.target == assigned)
            #expect(s.selection(channel: 9)?.resolution == .fallback)
            for (key, mapped): (UInt8, UInt8) in [(13, 86), (14, 87), (15, 27), (16, 28),
                (20, 32), (22, 34), (33, 35), (78, pc == 16 ? 78 : 29), (79, pc == 16 ? 79 : 30)] {
                let dest = try #require(s.noteTarget(key: key, velocity: 100, channel: 9))
                #expect(dest.preset == assigned)
                #expect(dest.key == mapped)
            }
            #expect(s.noteTarget(key: 25, velocity: 100, channel: 9)?.preset == brush)
            #expect(s.noteTarget(key: 86, velocity: 100, channel: 9) == nil)
        }
    }
}

@Test func xgAlternateDrumNamesNeedTheFullLayoutAndRightProgram() throws {
    let range = Fixture.Zone(generators: [(43, 27 + 256 * 87), (41, 0)])
    let layers = gsKit(16, "Rock Kit").zones
    for patch in [
        gsKit(16, "Rock Kit", first: 13),
        gsKit(16, "Rock Kit", first: 26),
        gsKit(16, "Rock Kit", skipping: [60]),
        gsKit(16, "Rock Kit", skipping: [87]),
        gsKit(16, "Analog Kit"),
        gsKit(24, "Electro Kit 2"),
        gsKit(25, "Analog Kit Remix"),
        .init(name: "Rock Kit", bank: 128, program: 16, zones: [range]),
        .init(name: "Rock Kit", bank: 128, program: 16, zones: layers + [range])
    ] {
        let font = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard"), patch]))
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
        s.send(Wire.select(127, 0, UInt8(patch.program), channel: 9))
        #expect(s.selection(channel: 9)?.resolution == .exact)
        #expect(s.noteTarget(key: 33, velocity: 95, channel: 9)?.key == 33)
    }
}

@Test func xgAlternateDrumNamesPreserveDirectKitsRulesAndOtherProfiles() throws {
    let plain = gsKit(16, "Rock Kit")
    let font = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, gsKit(0, "Standard Kit"), plain, gsKit(24, "Electro Kit"), gsKit(25, "Analog Kit")
    ]))
    let s = try Synthesizer(soundFont: font)
    let named = SoundFontAddress(bank: 128, program: 16)
    for profile in [MIDIProfile.sc55, .sc88, .sc88Pro, .gm2] {
        try s.configure(.init(profile: profile))
        s.send([0xc9, 16])
        #expect(s.selection(channel: 9)?.target == named)
        #expect(s.noteTarget(key: 33, velocity: 89, channel: 9)?.key == 33)
        #expect(s.noteTarget(key: 15, velocity: 89, channel: 9) == nil)
        if profile == .sc88Pro {
            s.send([0xc9, 26])
            #expect(s.selection(channel: 9)?.resolution == .retained)
        }
    }
    try s.configure(.init(profile: .xg, mappings: [
        .init(map: .xg, kind: .drum, program: 16, target: named)
    ]))
    s.send(Wire.select(127, 0, 16, channel: 9))
    #expect(s.selection(channel: 9)?.resolution == .rule)
    #expect(s.noteTarget(key: 33, velocity: 89, channel: 9)?.key == 33)
    try s.configure(.init(profile: .xg))
    #expect(s.select(bank: 128, program: 16, channel: 9))
    #expect(s.noteTarget(key: 33, velocity: 89, channel: 9)?.key == 33)
    let native = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, plain, Wire.patch(16256, 16, "Rock Kit")]))
    let dedicated = try Synthesizer(soundFont: native, configuration: .init(profile: .xg))
    dedicated.send(Wire.select(127, 0, 16, channel: 9))
    #expect(dedicated.noteTarget(key: 33, velocity: 89, channel: 9)?.preset.bank == 16256)
    #expect(dedicated.noteTarget(key: 33, velocity: 89, channel: 9)?.key == 33)
}

@Test func xgAlternateDrumNamesSurviveImportPreparationAndRestore() throws {
    let starter = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, gsKit(0, "Standard Kit")]))
    let extra = try Fixture.bank(Fixture.sf2(patches: [gsKit(25, "Analog Kit"), gsKit(40, "Brush Kit")]))
    let analog = SoundFontAddress(bank: 128, program: 25)
    let font = try starter.importing([analog, brush], from: extra)
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.xgOn),
        .init(time: 0, bytes: [0xc9, 25]),
        .init(time: 0, bytes: [0x99, 25, 101]),
        .init(time: 0.01, bytes: [0x89, 25, 0])
    ], duration: 0.05)
    #expect(try font.requiredPresets(for: file).contains(brush))
    for bank in [font, try font.preparing(for: file)] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
        s.send(Wire.select(127, 0, 25, channel: 9))
        let state = try s.snapshot()
        s.send(Wire.gm)
        try s.restore(state)
        #expect(s.noteTarget(key: 25, velocity: 101, channel: 9)?.preset == brush)
        #expect(s.noteTarget(key: 25, velocity: 101, channel: 9)?.key == 38)
        #expect(s.noteTarget(key: 15, velocity: 101, channel: 9)?.key == 27)
    }
}
