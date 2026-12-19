// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func sparseKit(_ pc: Int, _ name: String, from start: Int = 13,
                       omitting missing: Set<Int> = [], soft: Int? = nil) -> Fixture.Patch {
    let zones = (start...84).filter { !missing.contains($0) }.map { key in
        var generators = [(43, key * 257)]
        if key == soft { generators.append((44, 63 * 256 + 1)) }
        generators.append((41, 0))
        return Fixture.Zone(generators: generators)
    }
    return Fixture.Patch(name: name, bank: 128, program: pc, zones: zones)
}

private let standardKit = SoundFontAddress(bank: 128, program: 100)
private let analogKit = SoundFontAddress(bank: 128, program: 104)

private func mixedKitBank(_ standard: Fixture.Patch? = sparseKit(100, "XG Standard"),
                          _ extra: [Fixture.Patch] = []) throws -> SoundFont {
    var list = [Fixture.piano, Wire.patch(126, 0, "XG SFX"), Wire.patch(64, 0, "SFX"),
                sparseKit(1, "Standard 2", from: 29),
                sparseKit(101, "XG Room", omitting: [27]),
                sparseKit(103, "XG Electronic", omitting: [19, 28, 56]),
                sparseKit(104, "XG Analog", omitting: [19, 28], soft: 25)]
    if let standard { list.append(standard) }
    return try Fixture.bank(Fixture.sf2(patches: list + extra))
}

@Test func sharedPercussionIsResolvedPerKeyAndOnlyAcrossGaps() throws {
    let font = try mixedKitBank()
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: font, configuration: .init(profile: profile))
        for (pc, key): (UInt8, UInt8) in [(1, 14), (1, 27), (1, 28), (8, 27), (24, 19), (25, 19)] {
            s.send(Wire.select(127, 0, pc))
            let previous = s.selection()?.target
            #expect(previous != nil && previous != standardKit)
            let hit = try #require(s.noteTarget(key: key, velocity: 97))
            #expect(hit.key == key && hit.velocity == 97 && hit.preset == standardKit)
            #expect(s.selection()?.target == previous)
            #expect(s.noteTarget(key: 40, velocity: 97)?.preset == previous)
            #expect(s.noteTarget(key: 90, velocity: 97) == nil)
        }
        #expect(s.noteTarget(key: 28, velocity: 97) == nil)
        #expect(s.noteTarget(key: 25, velocity: 63)?.preset == analogKit)
        #expect(s.noteTarget(key: 25, velocity: 64) == nil)
        s.send([0xc0, 24])
        #expect(s.noteTarget(key: 28, velocity: 97) == nil)
        #expect(s.noteTarget(key: 56, velocity: 97) == nil)
    }
}

@Test func sharedPercussionRequiresAnIdentifiableStandardLayout() throws {
    for bank in [try mixedKitBank(nil), try mixedKitBank(Wire.patch(128, 100, "XG Standard")),
                 try mixedKitBank(sparseKit(100, "XG Custom")),
                 try mixedKitBank(sparseKit(100, "XG Standard", omitting: [21]))] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
        s.send(Wire.select(127, 0, 24))
        #expect(s.noteTarget(key: 19, velocity: 90) == nil)
    }
    let bank = try mixedKitBank(sparseKit(100, "XG Std"), [
        sparseKit(102, "XG Custom", omitting: [19]), sparseKit(106, "XG Brush", omitting: [35, 19]),
        .init(name: "Dedicated", bank: 16256, program: 25, zones: sparseKit(104, "Kit", omitting: [19]).zones)
    ])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    for pc: UInt8 in [16, 25, 40] {
        s.send(Wire.select(127, 0, pc))
        #expect(s.noteTarget(key: 19, velocity: 90) == nil)
    }
}

@Test func sharedPercussionPreservesDirectPatchesAndCustomMappings() throws {
    let font = try mixedKitBank()
    let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
    for (pc, target): (UInt8, SoundFontAddress) in [(1, .init(bank: 128, program: 1)), (25, analogKit)] {
        try s.configure(.init(profile: .xg, mappings: [
            .init(map: .xg, kind: .drum, program: pc, target: target)
        ]))
        s.send(Wire.select(127, 0, pc, channel: 9))
        #expect(s.selection(channel: 9)?.resolution == .rule)
        #expect(s.noteTarget(key: 19, velocity: 94, channel: 9) == nil)
        try s.configure(.init(profile: .xg))
        #expect(s.select(bank: target.bank, program: target.program, channel: 9))
        #expect(s.noteTarget(key: 19, velocity: 94, channel: 9) == nil)
    }
    try s.configure(.init(profile: .sc88Pro))
    s.send([0xc9, 1])
    #expect(s.noteTarget(key: 19, velocity: 84, channel: 9) == nil)
}

@Test func sharedPercussionPreparesTheFallbackAndRebindsTheSavedKit() throws {
    let font = try mixedKitBank()
    let profile = MIDIConfiguration(profile: .xg)
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: [0xc9, 25]),
        .init(time: 0.01, bytes: [0x99, 19, 110]),
        .init(time: 0.04, bytes: [0x89, 19, 64])
    ], duration: 0.1)
    let needed = try font.requiredPresets(for: file, configuration: profile)
    #expect(needed.contains(standardKit) && needed.contains(analogKit))
    let partial = try Synthesizer(soundFont: font.preparing([analogKit]), configuration: profile)
    partial.send([0xc9, 25])
    #expect(partial.noteTarget(key: 19, velocity: 90, channel: 9) == nil)
    var outputs = [[Float]]()
    for source in [font, try font.preparing(for: file, configuration: profile)] {
        let s = try Synthesizer(soundFont: source, configuration: profile)
        s.send([0xc9, 25, 126])
        #expect(s.selection(channel: 9)?.resolution == .retained)
        let state = try s.snapshot()
        s.send([0xc9, 0])
        try s.restore(state)
        #expect(s.noteTarget(key: 19, velocity: 90, channel: 9)?.preset == standardKit)
        s.send([0x99, 19, 90])
        let audio = s.render(frames: 512)
        #expect(audio.contains { $0 != 0 })
        outputs.append(audio)
        s.send(Wire.xg([0x30, 19, 10, 0]))
        #expect(s.noteTarget(key: 19, velocity: 90, channel: 9) == nil)
    }
    #expect(outputs[0] == outputs[1])
}
