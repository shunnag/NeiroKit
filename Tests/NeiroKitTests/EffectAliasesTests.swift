// SPDX-License-Identifier: MIT
import NeiroCore
import NeiroKit
import Testing

private func effectBank(_ patches: [Fixture.Patch]) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.high, Fixture.drum] + patches))
}

private func individualEffects() -> [(UInt8, UInt16, UInt16, String)] {
    [
        (0, 1, 120, "Gtr. Cut Noise"), (1, 3, 120, "Gt.CutNoise2"), (2, 4, 120, "Dist.CutNoiz"),
        (3, 2, 120, "String Slap"), (4, 5, 120, "Bass Slide"), (5, 6, 120, "Pick Scrape"),
        (16, 1, 121, "Fl. Key Click"),
        (32, 1, 122, "001:122 Rain"), (33, 2, 122, "Thunder"), (34, 3, 122, "WIND"),
        (35, 4, 122, "Stream/River"), (36, 5, 122, "Bubble"),
        (48, 1, 123, "Dog"), (49, 2, 123, "Horse-Gallop"), (50, 3, 123, "Bird  2"),
        (51, 4, 123, "Kitty"), (52, 5, 123, "Growl"),
        (65, 2, 124, "Door Creaking"), (66, 3, 124, "Door Slam"), (67, 4, 124, "Scratch"),
        (68, 7, 124, "Scratch 2"), (69, 5, 124, "Wind Chimes"), (70, 1, 124, "Telephone 2"),
        (80, 1, 125, "Car-Engine"), (81, 2, 125, "Car-Stop"), (82, 3, 125, "Car-Pass"),
        (83, 4, 125, "Car-Crash"), (84, 5, 125, "Siren"), (85, 6, 125, "Train"),
        (86, 7, 125, "Jet Plane"), (87, 8, 125, "StarShip"), (88, 9, 125, "Burst Noise"),
        (96, 1, 126, "Laughs"), (97, 2, 126, "Screaming"), (98, 3, 126, "Punch"),
        (99, 4, 126, "Heart Beat"), (100, 5, 126, "Footsteps"), (101, 6, 126, "Applause 2"),
        (112, 1, 127, "Machine Gun"), (113, 2, 127, "Lazergun"), (114, 3, 127, "Explosion")
    ]
}

@Test func effectAliasesUseMatchingIndividualGSPatches() throws {
    let list = individualEffects()
    let bank = try effectBank(list.map { Wire.patch(Int($0.1), Int($0.2), $0.3) })
    let synth = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    for (pc, variation, program, _) in list {
        synth.send(Wire.select(64, 0, pc))
        let request = try #require(synth.selection())
        #expect(request.kind == .sfx)
        #expect(request.program == pc)
        #expect(request.target == SoundFontAddress(bank: variation, program: program))
        #expect(request.resolution == .fallback)
        #expect(request.reason == .missingPreset)
    }
    for pc: UInt8 in 0...127 where !list.contains(where: { $0.0 == pc }) {
        synth.send(Wire.select(64, 0, pc))
        #expect(synth.selection()?.target == nil)
    }
}

@Test func effectAliasesRespectProfileAndPresetIdentity() throws {
    let bank = try effectBank([
        Wire.patch(1, 122, "Rain"), Wire.patch(2, 122, "Wind"), Wire.patch(3, 122, "Thunder"),
        Wire.patch(4, 120, "Dist.CutNoiz"), Wire.patch(6, 125, "Train whistle"),
        Wire.patch(1, 123, "Dogmatic"), Wire.patch(9, 124, "Door")
    ])
    let s = try Synthesizer(soundFont: bank)
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        try s.configure(.init(profile: profile))
        s.send(Wire.select(64, 0, 32))
        #expect(s.selection()?.target == .init(bank: 1, program: 122))
        for pc: UInt8 in [33, 34, 48, 66, 85] {
            s.send(Wire.select(64, 0, pc))
            #expect(s.selection()?.resolution == .silent)
        }
        s.send(Wire.select(64, 1, 32))
        #expect(s.selection()?.reason == .unknownBank)
        s.send(Wire.select(64, 0, 2))
        #expect(s.selection()?.reason == (profile == .xg ? .missingPreset : .unknownProgram))
        s.send(Wire.select(0, 64, 32))
        #expect(s.selection()?.target != .init(bank: 1, program: 122))
    }
    try s.configure(.init(profile: .sc88Pro))
    s.send(Wire.select(1, 0, 122))
    #expect(s.selection()?.resolution == .exact)
    #expect(s.selection()?.target == .init(bank: 1, program: 122))
}

@Test func effectAliasesDeferToXGAndCustomRules() throws {
    let bank = try effectBank([
        Wire.patch(1, 122, "Rain"), Wire.patch(2, 122, "Thunder"), Wire.patch(3, 122, "Wind"),
        Wire.patch(4, 122, "Stream"), Wire.patch(5, 122, "Bubble"),
        Wire.patch(8192, 32, "Native"), Wire.patch(64, 32, "Sfx_Shower"),
        Wire.patch(64, 33, "Sfx_Storm"), Wire.patch(125, 33, "SFX Thunder"),
        Wire.patch(125, 34, "SFX wind")
    ])
    let other = SoundFontAddress(bank: 0, program: 1)
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg, mappings: [
        .init(map: .xg, kind: .sfx, program: 35, target: nil),
        .init(map: .xg, kind: .sfx, program: 36, target: other)
    ]))
    let expected: [(UInt8, UInt16?, MIDIResolution)] = [
        (32, 8192, .exact), (33, 64, .alias), (34, 125, .alias), (35, nil, .rule), (36, 0, .rule)
    ]
    for (pc, target, resolution) in expected {
        s.send(Wire.select(64, 0, pc))
        #expect(s.selection()?.target?.bank == target)
        #expect(s.selection()?.resolution == resolution)
    }
    #expect(s.selection()?.target == other)
}

@Test func effectAliasesSurvivePreparationAndStateRestore() throws {
    let bank = try effectBank([Wire.patch(6, 125, "Train", high: true)])
    let piano = SoundFontAddress(bank: 0, program: 0)
    let train = SoundFontAddress(bank: 6, program: 125)
    let prepared = try bank.preparing([piano, train])
    let s = try Synthesizer(soundFont: prepared)
    s.send(Wire.xgOn + Wire.select(64, 0, 85))
    let saved = try s.snapshot()
    #expect(s.selection()?.target == train)
    s.send(Wire.gm)
    try s.restore(saved)
    #expect(s.selection()?.target == train)
    s.send([0x90, 69, 100])
    #expect(s.render(frames: 512).contains { $0 != 0 })
    let without = try Synthesizer(soundFont: bank.preparing([piano]))
    without.send(Wire.xgOn + Wire.select(64, 0, 85) + [0x90, 69, 100])
    #expect(without.selection()?.resolution == .silent)
    #expect(without.render(frames: 512).allSatisfy { $0 == 0 })
}

@Test func effectAliasesKeepScratchVariantsSeparateWhenAvailable() throws {
    let first = SoundFontAddress(bank: 4, program: 124)
    let second = SoundFontAddress(bank: 7, program: 124)
    let one = Wire.patch(4, 124, "Scratch")
    for bank in [try effectBank([one]), try effectBank([one, Wire.patch(7, 124, "Tape Rewind")])] {
        for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
            let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
            s.send(Wire.select(64, 0, 68))
            #expect(s.selection()?.target == first)
            #expect(s.selection()?.resolution == .fallback)
            #expect(s.selection()?.program == 68)
        }
    }
    let both = try effectBank([one, Wire.patch(7, 124, "007:124 Scratch 2")])
    let s = try Synthesizer(soundFont: both)
    s.send(Wire.xgOn + Wire.select(64, 0, 67))
    #expect(s.selection()?.target == first)
    s.send([0xc0, 68])
    #expect(s.selection()?.target == second)
    let subset = try Synthesizer(soundFont: both.preparing([first]))
    subset.send(Wire.xgOn + Wire.select(64, 0, 68))
    #expect(subset.selection()?.resolution == .silent)
}

@Test func effectAliasesCheckEveryMU100AddressInMixedBanks() throws {
    var patches = (0..<128).map { Wire.patch(64, $0, "Sfx_Test") }
    patches.append(Wire.patch(126, 0, "XG SFX"))
    let bank = try effectBank(patches)
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    let published: Set<UInt8> = [
        0, 1, 2, 3, 4, 5, 16, 32, 33, 34, 35, 36, 37, 38,
        48, 49, 50, 51, 52, 53, 54, 55, 56, 57,
        64, 65, 66, 67, 68, 69, 70,
        80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92,
        96, 97, 98, 99, 100, 101, 112, 113, 114, 115, 116
    ]
    for pc: UInt8 in 0...127 {
        s.send(Wire.select(64, 0, pc))
        if published.contains(pc) {
            #expect(s.selection()?.target == .init(bank: 64, program: UInt16(pc)))
        } else {
            #expect(s.selection()?.reason == .unknownProgram)
        }
    }
}

@Test func flatXGEffectsCheckBankProgramAndWholeLabel() throws {
    let aliases: [(Int, String)] = [
        (0, "Guitar Cut 1"), (1, "Guitar-Cut 2"), (3, "String Slap"),
        (16, "Key Click"), (32, "Rain Ambience"), (34, "Wind Gust"), (35, "Stream"),
        (37, "125:037 Feed"), (54, "Ghost"), (55, "Maou"), (64, "Phone Call"),
        (65, "Door Open"), (66, "Door Close"), (80, "Car Start"), (81, "Car Brake"),
        (89, "Roller Coaster"), (90, "UNDERWATER"), (115, "Fireworks")
    ]
    let bank = try effectBank(aliases.map { Wire.patch(125, $0.0, $0.1) } + [
        Wire.patch(125, 48, "Dog Piano"), Wire.patch(125, 49, "Dog"),
        Wire.patch(64, 90, "Poly Synth"), Wire.patch(64, 33, "Thunder"),
        Wire.patch(125, 96, "Laugh"), Wire.patch(0, 96, "LAUGH"),
        Wire.patch(125, 72, "Firework")
    ])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    for (pc, _) in aliases {
        s.send(Wire.select(64, 0, UInt8(pc)))
        #expect(s.selection()?.target == .init(bank: 125, program: UInt16(pc)))
        #expect(s.selection()?.resolution == .alias)
    }
    for pc: UInt8 in [33, 48, 49, 72, 96] {
        s.send(Wire.select(64, 0, pc))
        #expect(s.selection()?.resolution == .silent)
    }
    s.send(Wire.select(64, 1, 90))
    #expect(s.selection()?.reason == .unknownBank)
    s.send(Wire.select(0, 64, 90))
    #expect(s.selection()?.target == .init(bank: 64, program: 90))
    s.send(Wire.select(0, 125, 90))
    #expect(s.selection()?.target != .init(bank: 125, program: 90))
    #expect(s.selection()?.reason == .conflictingPreset)
    s.send(Wire.select(0, 125, 48))
    #expect(s.selection()?.target == .init(bank: 125, program: 48))
}

@Test func flatXGEffectsPreserveNativeAndUserPrecedence() throws {
    let bank = try effectBank([
        Wire.patch(125, 32, "Rain"), Wire.patch(1, 122, "Rain"),
        Wire.patch(125, 33, "Thunder"), Wire.patch(64, 33, "Sfx_Storm"),
        Wire.patch(125, 37, "Feed"), Wire.patch(8192, 37, "Custom"),
        Wire.patch(125, 54, "Ghost"), Wire.patch(125, 55, "Cow"),
        Wire.patch(125, 90, "Submarin"), Wire.patch(125, 115, "Firework")
    ])
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        for (pc, expected): (UInt8, UInt16) in [(32, 125), (33, 64), (37, 8192), (90, 125), (115, 125)] {
            s.send(Wire.select(64, 0, pc))
            #expect(s.selection()?.target == .init(bank: expected, program: UInt16(pc)))
        }
        s.send(Wire.select(64, 0, 54))
        #expect(s.selection()?.target?.bank == (profile == .xg ? 125 : nil))
        s.send(Wire.select(64, 0, 55))
        #expect(s.selection()?.resolution == .silent)
        try s.configure(.init(profile: profile, mappings: [
            .init(map: profile, kind: .sfx, program: 32, target: nil),
            .init(map: profile, kind: .sfx, program: 33, target: .init(bank: 0, program: 1))
        ]))
        s.send(Wire.select(64, 0, 32))
        #expect(s.selection()?.resolution == .rule)
        #expect(s.selection()?.target == nil)
        s.send(Wire.select(64, 0, 33))
        #expect(s.selection()?.target == .init(bank: 0, program: 1))
    }
}

@Test func flatXGEffectsKeepReversedPairInPreparedLiveAndSavedState() throws {
    let stream = SoundFontAddress(bank: 125, program: 34)
    let wind = SoundFontAddress(bank: 125, program: 35)
    let donor = try effectBank([
        Wire.patch(125, 34, "Stream"), Wire.patch(125, 35, "Wind Gust", high: true)
    ])
    let base = try effectBank([])
    let first = try base.importing([stream], from: donor)
    let incomplete = try Synthesizer(soundFont: first)
    incomplete.send(Wire.xgOn + Wire.select(64, 0, 35))
    #expect(incomplete.selection()?.resolution == .silent)
    let bank = try first.importing([wind], from: donor)
    for (pc, target): (UInt8, SoundFontAddress) in [(34, wind), (35, stream)] {
        let messages: [[UInt8]] = [[0xb0, 0, 64], [0xb0, 32, 0], [0xc0, pc], [0x90, 60, 110]]
        let events = ([Wire.xgOn] + messages).map { MIDIFile.Event(time: 0, bytes: $0) }
        let file = try MIDIFile(events: events, duration: 0.1)
        #expect(try bank.requiredPresets(for: file).contains(target))
        let ready = try bank.preparing([target])
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
        #expect(live.sendSystemExclusive(Wire.xgOn))
        let serial = try Synthesizer(soundFont: bank)
        serial.send(Wire.xgOn)
        for message in messages.dropLast() {
            serial.send(message)
            #expect(live.sendChannelMessages(message))
        }
        #expect(serial.selection()?.target == target)
        let restored = try Synthesizer(soundFont: bank)
        try restored.restore(serial.snapshot())
        #expect(restored.selection() == serial.selection())
        // A snapshot restores the MIDI controls. Issue a new Note On.
        let note = try #require(messages.last)
        serial.send(note)
        restored.send(note)
        #expect(live.sendChannelMessages(note))
        var samples = [Float](repeating: 0, count: 1024)
        samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(samples.contains { $0 != 0 })
        #expect(samples == serial.render(frames: 512))
        #expect(samples == restored.render(frames: 512))
        #expect(live.overruns == 0)
    }
}

@Test func flatXGEffectsCannotBecomeDefaultMelodicVoices() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [Wire.patch(125, 37, "Feed")]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(0, 0, 5))
    #expect(s.selection()?.target == nil)
    s.send(Wire.select(64, 0, 37))
    #expect(s.selection()?.target == .init(bank: 125, program: 37))
}

@Test func descriptiveGSEffectsMatchOnlyAtTheirPublishedAddresses() throws {
    let pairs: [(UInt8, UInt8, UInt8, String)] = [
        (16, 1, 121, "Key Click"), (32, 1, 122, "Rain Ambience"), (35, 4, 122, "River"),
        (48, 1, 123, "Dog Bark"), (65, 2, 124, "Door Open"), (66, 3, 124, "Door Close"),
        (67, 4, 124, "Record Scratch"), (80, 1, 125, "Car Start"), (81, 2, 125, "Car Brake"),
        (84, 5, 125, "Siren Warning"), (85, 6, 125, "Train Ambience"), (96, 1, 126, "Girl's Laugh")
    ]
    let patches = pairs.map { Wire.patch(Int($0.1), Int($0.2), $0.3, high: true) }
    let bank = try effectBank(patches + [
        Wire.patch(1, 120, "Key Click"), Wire.patch(3, 122, "River"),
        Wire.patch(9, 125, "Glitch Noise"), Wire.patch(3, 127, "Boom"),
        Wire.patch(3, 123, "Bird Single"), Wire.patch(1, 124, "Traditional Phone"),
        Wire.patch(2, 126, "Laughing Orchestra")
    ])
    let s = try Synthesizer(soundFont: bank)
    for (pc, msb, program, _) in pairs {
        let target = SoundFontAddress(bank: UInt16(msb), program: UInt16(program))
        s.send(Wire.xgOn + Wire.select(64, 0, pc))
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.resolution == .fallback)
        s.send([0xf0, 0x7e, 0x7f, 9, 3, 0xf7] + Wire.select(121, msb, program))
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.resolution == .alias)
        s.send([0x90, 60, 100])
        #expect(s.render(frames: 512).contains { $0 != 0 })
    }
    for pc: UInt8 in [0, 34, 50, 70, 88, 97, 114] {
        s.send(Wire.xgOn + Wire.select(64, 0, pc))
        #expect(s.selection()?.resolution == .silent)
    }
}

@Test func gm2UsesOnlySharedXGEffects() throws {
    let base = (120...127).map { Wire.patch(0, $0, "Basic") }
    let list = individualEffects()
    let fx = list.map { Wire.patch(125, Int($0.0), $0.3, high: true) }
    let font = try effectBank(base + fx)
    let s = try Synthesizer(soundFont: font, configuration: .init(profile: .gm2))
    let last: [UInt8] = [2, 1, 5, 3, 5, 9, 5, 3]
    var matches = 0
    for pc in UInt8(120)...127 {
        for lsb in UInt8(0)...127 {
            s.send(Wire.select(121, lsb, pc))
            let selected = try #require(s.selection())
            #expect(selected.map == .gm2 && selected.kind == .melodic)
            #expect(selected.program == pc && selected.lsb == lsb)
            if lsb > 0 && lsb <= last[Int(pc) - 120] {
                let target = try #require(list.first { $0.1 == lsb && $0.2 == pc })
                #expect(selected.resolution == .alias)
                #expect(selected.target == SoundFontAddress(bank: 125, program: UInt16(target.0)))
                matches += 1
            } else {
                #expect(selected.resolution == (lsb == 0 ? .exact : .fallback))
                #expect(selected.target == SoundFontAddress(bank: 0, program: UInt16(pc)))
            }
        }
    }
    #expect(matches == 33)
}

@Test func gm2PrefersRulesPackedVariationsAndVerifiedGSEffects() throws {
    let font = try effectBank([
        Wire.patch(0, 125, "Basic"), Wire.patch(15493, 125, "Custom GM2"),
        Wire.patch(5, 125, "Siren"), Wire.patch(8192, 84, "Siren"),
        Wire.patch(64, 84, "SFX Siren"), Wire.patch(125, 84, "Siren")
    ])
    let changes = Wire.select(121, 5, 125)
    let targets: [SoundFontAddress] = [
        .init(bank: 15493, program: 125), .init(bank: 5, program: 125),
        .init(bank: 8192, program: 84), .init(bank: 64, program: 84), .init(bank: 125, program: 84),
        .init(bank: 0, program: 125)
    ]
    let types: [MIDIResolution] = [.exact, .alias, .alias, .alias, .alias, .fallback]
    let rules: [MIDIMapping] = [
        .init(map: .xg, kind: .sfx, program: 84, target: nil),
        .init(map: .gm2, kind: .melodic, variation: 5, program: 125, target: nil)
    ]
    for (i, target) in targets.enumerated() {
        let subset = try font.preparing(Array(targets[i...]))
        let s = try Synthesizer(soundFont: subset, configuration: .init(profile: .gm2, mappings: [rules[0]]))
        s.send(changes)
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.resolution == types[i])
        let state = try s.snapshot()
        s.reset()
        try s.restore(state)
        #expect(s.selection()?.target == target)
        s.send([0x90, 60, 100])
        #expect(s.render(frames: 512).contains { $0 != 0 })
        let muted = try Synthesizer(soundFont: subset, configuration: .init(profile: .gm2, mappings: rules))
        muted.send(changes)
        #expect(muted.selection()?.resolution == .rule)
        #expect(muted.selection()?.target == nil)
    }
}

@Test func gm2RejectsUnrelatedNamesMirrorsAndXGOnlyVariations() throws {
    let font = try effectBank([
        Wire.patch(0, 122, "Sea"), Wire.patch(0, 125, "Rotor"),
        Wire.patch(0, 32, "Rain"), Wire.patch(125, 32, "Rain"),
        Wire.patch(8192, 84, "Other"), Wire.patch(64, 84, "SFX Custom"),
        Wire.patch(125, 84, "Siren Pad"), Wire.patch(125, 89, "Coaster"),
        Wire.patch(64, 33, "Thunder"), Wire.patch(125, 34, "Stream"),
        Wire.patch(0, 36, "Bubble"), Wire.patch(64, 36, "SFX_Bubble")
    ])
    let s = try Synthesizer(soundFont: font, configuration: .init(profile: .gm2))
    for (lsb, pc): (UInt8, UInt8) in [(1, 122), (2, 122), (3, 122), (4, 122), (5, 122), (5, 125), (10, 125)] {
        s.send(Wire.select(121, lsb, pc))
        #expect(s.selection()?.resolution == .fallback)
        #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: UInt16(pc)))
    }
    s.send(Wire.select(121, 1, 127))
    #expect(s.selection()?.target == nil)
}

@Test func gm2XGWindAndStreamSurviveFilePreparationAndLiveRendering() throws {
    let font = try effectBank([Wire.patch(125, 34, "Stream"), Wire.patch(125, 35, "Wind", high: true)])
    let mode: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 3, 0xf7]
    for (lsb, pc): (UInt8, UInt16) in [(3, 35), (4, 34)] {
        let changes: [[UInt8]] = [[0xb0, 0, 121], [0xb0, 32, lsb], [0xc0, 122], [0x90, 60, 100]]
        let file = try MIDIFile(events: ([mode] + changes).map { .init(time: 0, bytes: $0) }, duration: 0.1)
        let target = SoundFontAddress(bank: 125, program: pc)
        #expect(try font.requiredPresets(for: file).contains(target))
        let subset = try font.preparing(for: file)
        let live = try LiveInstrument(prepared: subset, sampleRate: 48_000)
        #expect(live.sendSystemExclusive(mode))
        let synth = try Synthesizer(soundFont: font)
        synth.send(mode)
        for message in changes {
            synth.send(message)
            #expect(live.sendChannelMessages(message))
        }
        #expect(synth.selection()?.target == target)
        var samples = [Float](repeating: 0, count: 1024)
        samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(samples.contains { $0 != 0 })
        #expect(samples == synth.render(frames: 512))
        #expect(live.overruns == 0)
    }
}

@Test func gm2ReportsTheOriginalRequestAndActualEffectToCHosts() throws {
    try Fixture.withFile(Fixture.sf2(patches: [Fixture.piano, Wire.patch(125, 84, "Siren")])) { url in
        let bank = try #require(neiro_bank_open(url.path, nil, 0))
        let s = try #require(neiro_synth_create(bank, 48_000, 8))
        neiro_bank_free(bank)
        defer { neiro_synth_free(s) }
        #expect(neiro_synth_configure(s, NEIRO_GM2.rawValue, 0, nil, 0) == 1)
        let request = Wire.select(121, 5, 125)
        neiro_synth_send(s, request, request.count)
        var info = NeiroSelection()
        #expect(neiro_synth_selection(s, 0, &info) == 1)
        #expect(info.msb == 121 && info.lsb == 5 && info.program == 125)
        #expect(info.has_preset == 1 && info.bank == 125 && info.preset == 84)
        #expect(info.resolution == NEIRO_ALIAS.rawValue)
    }
}
