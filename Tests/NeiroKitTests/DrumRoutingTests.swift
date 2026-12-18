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
