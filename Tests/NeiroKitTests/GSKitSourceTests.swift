// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func gsSet(_ program: Int, _ label: String, keys: ClosedRange<Int> = 27...84,
                   transpose: Int = 0, omit: Set<Int> = []) -> Fixture.Patch {
    let zones = keys.filter { !omit.contains($0) }.map { n in
        Fixture.Zone(generators: [(43, n * 257), (51, transpose), (41, 0)])
    }
    return Fixture.Patch(name: label, bank: 128, program: program, zones: zones)
}

private let lowDrums = gsSet(96, "Standard Drum", transpose: 12)
private let shortPower = gsSet(16, "Rock", keys: 29...84)
private let electronic = gsSet(24, "Electronic", transpose: -12)
private let analog = gsSet(25, "TR-808", transpose: 12)
private let danceMachines: Set<Int> = [35, 42, 44, 46, 49, 51, 56]

private func machineBank(_ sets: [Fixture.Patch]) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [Fixture.piano] + sets))
}

private func machinePlayer(_ bank: SoundFont, _ profile: MIDIProfile = .sc88Pro,
                           _ rules: [MIDIMapping] = []) throws -> Synthesizer {
    try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: profile, mappings: rules))
}

@Test func gsSharedLowNotesOnlySupplyMissingHighQAndSlap() throws {
    let bank = try machineBank([Fixture.drum, shortPower, lowDrums])
    let extra = SoundFontAddress(bank: 128, program: 96)
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try machinePlayer(bank, profile)
        s.send([0xc9, 16])
        let selected = try #require(s.selection(channel: 9))
        #expect(selected.resolution == .exact && selected.target == .init(bank: 128, program: 16))
        for key: UInt8 in 27...28 {
            let hit = try #require(s.noteTarget(key: key, velocity: 105, channel: 9))
            #expect(hit.preset == extra && hit.key == key)
        }
        #expect(s.noteTarget(key: 29, velocity: 100, channel: 9)?.preset == selected.target)
        #expect(s.noteTarget(key: 26, velocity: 100, channel: 9) == nil)
        s.send([0xc9, 72, 0xb9, 32, 3])
        #expect(s.selection(channel: 9)?.resolution == .retained)
        let state = try s.snapshot()
        s.reset()
        try s.restore(state)
        #expect(s.noteTarget(key: 27, velocity: 80, channel: 9)?.preset == extra)
        #expect(s.select(bank: 128, program: 16, channel: 9))
        #expect(s.noteTarget(key: 27, velocity: 80, channel: 9) == nil)
    }
    let user = try machinePlayer(bank, .sc88, [
        .init(map: .sc88, kind: .drum, program: 16, target: .init(bank: 128, program: 16))
    ])
    user.send([0xc9, 16])
    #expect(user.selection(channel: 9)?.resolution == .rule)
    #expect(user.noteTarget(key: 27, velocity: 80, channel: 9) == nil)
}

@Test func gsSharedLowNotesPreserveLayersAndDoNotGuessBetweenKits() throws {
    var custom = shortPower
    custom.zones.append(.init(generators: [(43, 27 * 257), (44, 64 * 256), (41, 0)]))
    let b = try machineBank([Fixture.drum, custom, lowDrums])
    let s = try machinePlayer(b)
    s.send([0xc9, 16])
    #expect(s.noteTarget(key: 27, velocity: 64, channel: 9)?.preset.program == 16)
    #expect(s.noteTarget(key: 27, velocity: 65, channel: 9) == nil)
    #expect(s.noteTarget(key: 28, velocity: 65, channel: 9)?.preset.program == 96)
    let alternate = gsSet(88, "Standard Kit")
    let both = try machineBank([Fixture.drum, shortPower, lowDrums, alternate])
    for source in [both, try both.preparing([.init(bank: 128, program: 16), .init(bank: 128, program: 96)])] {
        let p = try machinePlayer(source)
        p.send([0xc9, 16])
        #expect(p.noteTarget(key: 27, velocity: 80, channel: 9) == nil)
    }
    let canonical = try machinePlayer(machineBank([gsSet(0, "Standard"), shortPower, lowDrums, alternate]))
    canonical.send([0xc9, 16])
    #expect(canonical.noteTarget(key: 27, velocity: 80, channel: 9)?.preset.program == 0)
}

@Test func gsSharedLowNotesRequireRecognizableLayoutsAtBothEnds() throws {
    let other = gsSet(16, "Private", keys: 29...84)
    let orchestra = gsSet(48, "Orchestra", keys: 29...84)
    let sparse = gsSet(8, "Room", keys: 29...84, omit: [38])
    let s = try machinePlayer(machineBank([Fixture.drum, other, orchestra, sparse, lowDrums]))
    for program: UInt8 in [8, 16, 48] {
        s.send([0xc9, program])
        #expect(s.selection(channel: 9)?.resolution == .exact)
        #expect(s.noteTarget(key: 28, velocity: 80, channel: 9) == nil)
    }
    for bad in [gsSet(96, "Piano"), gsSet(96, "Standard Drum", omit: [31]),
                gsSet(96, "Standard Kit", keys: 13...84), Wire.patch(128, 96, "Standard")] {
        let h = try machinePlayer(machineBank([Fixture.drum, shortPower, bad]))
        h.send([0xc9, 16])
        #expect(h.noteTarget(key: 28, velocity: 80, channel: 9) == nil)
    }
    let gm = try machinePlayer(machineBank([Fixture.drum, shortPower, lowDrums]), .gm)
    gm.send([0xc9, 16])
    #expect(gm.noteTarget(key: 27, velocity: 80, channel: 9)?.preset.program != 96)
}

@Test func gsDanceUsesTheElectronicAndMachineFamiliesOnlyForTheMissingProgram() throws {
    let bank = try machineBank([Fixture.drum, electronic, analog])
    for profile: MIDIProfile in [.sc88, .sc88Pro] {
        let s = try machinePlayer(bank, profile)
        s.send([0xc9, 26])
        let choice = try #require(s.selection(channel: 9))
        #expect(choice.program == 26 && choice.resolution == .fallback && choice.reason == .missingPreset)
        #expect(choice.target?.program == 24)
        for key: UInt8 in 27...84 {
            let hit = try #require(s.noteTarget(key: key, velocity: 100, channel: 9))
            #expect(hit.preset.program == (danceMachines.contains(Int(key)) ? 25 : 24))
            #expect(hit.key == key)
        }
        s.send([0xc9, 72])
        let state = try s.snapshot()
        s.reset()
        try s.restore(state)
        #expect(s.selection(channel: 9)?.resolution == .retained)
        #expect(s.noteTarget(key: 36, velocity: 100, channel: 9)?.preset.program == 24)
        #expect(s.noteTarget(key: 42, velocity: 100, channel: 9)?.preset.program == 25)
        s.send([0xc9, 24])
        #expect(s.noteTarget(key: 42, velocity: 100, channel: 9)?.preset.program == 24)
    }
    for profile: MIDIProfile in [.sc55, .sc55Map] {
        let s = try machinePlayer(bank, profile)
        s.send([0xc9, 26])
        #expect(s.selection(channel: 9)?.resolution == .retained)
    }
    let native = try machinePlayer(machineBank([Fixture.drum, electronic, analog, gsSet(26, "Dance")]))
    native.send([0xc9, 26])
    #expect(native.selection(channel: 9)?.resolution == .exact)
    #expect(native.noteTarget(key: 42, velocity: 99, channel: 9)?.preset.program == 26)
    let rule = MIDIMapping(map: .sc88Pro, kind: .drum, program: 26, target: .init(bank: 128, program: 24))
    let custom = try machinePlayer(bank, .sc88Pro, [rule])
    custom.send([0xc9, 26])
    #expect(custom.selection(channel: 9)?.resolution == .rule)
    #expect(custom.noteTarget(key: 42, velocity: 99, channel: 9)?.preset.program == 24)
}

@Test func gsDanceRejectsUnrelatedPatchesAndKeepsTheBestAvailableKit() throws {
    for patch in [Wire.patch(128, 24, "Electronic"), gsSet(24, "Power"), gsSet(24, "Electronic", omit: [42])] {
        let s = try machinePlayer(machineBank([Fixture.drum, patch, analog]))
        s.send([0xc9, 26])
        #expect(s.selection(channel: 9)?.resolution == .retained)
        #expect(s.noteTarget(key: 42, velocity: 90, channel: 9)?.preset.program == 0)
    }
    let single = try machinePlayer(machineBank([Fixture.drum, electronic, gsSet(25, "Private")]))
    single.send([0xc9, 26])
    #expect(single.noteTarget(key: 46, velocity: 80, channel: 9)?.preset.program == 24)
    let partial = try machinePlayer(machineBank([Fixture.drum, gsSet(24, "Electronic", omit: [58]),
                                                 gsSet(25, "TR-808", omit: [44])]))
    partial.send([0xc9, 26])
    #expect(partial.noteTarget(key: 44, velocity: 80, channel: 9)?.preset.program == 24)
    #expect(partial.noteTarget(key: 58, velocity: 80, channel: 9)?.preset.program == 25)
    #expect(partial.noteTarget(key: 109, velocity: 80, channel: 9) == nil)
}

@Test func gsAlternateNotesPrepareOnlyRequiredSourcesAndMatchAnExplicitReference() throws {
    let source = try machineBank([Fixture.drum, electronic, analog, lowDrums, shortPower])
    var power = shortPower
    power.zones += lowDrums.zones.prefix(2)
    var dance = gsSet(26, "Dance", transpose: -12, omit: danceMachines)
    dance.zones += analog.zones.enumerated().compactMap { i, z in danceMachines.contains(i + 27) ? z : nil }
    let reference = try machineBank([Fixture.drum, power, dance])
    let full = try machinePlayer(source)
    let expected = try machinePlayer(reference)
    let config = MIDIConfiguration(profile: .sc88Pro)
    let messages: [[UInt8]] = [
        [0xc9, 16], [0x99, 27, 114], [0x89, 27, 0], [0xc9, 26],
        [0x99, 42, 87], [0x99, 36, 111], [0x99, 46, 93], [0x89, 36, 0], [0xb9, 120, 0]
    ]
    func file(_ bytes: [[UInt8]]) throws -> MIDIFile {
        let events: [MIDIFile.Event] = bytes.enumerated().map { i, event in
            .init(time: Double(i) / 100, bytes: event, port: 0)
        }
        return try MIDIFile(events: events, duration: 0.25)
    }
    let input = try file(messages)
    let extra = SoundFontAddress(bank: 128, program: 96)
    let machine = SoundFontAddress(bank: 128, program: 25)
    let all = try source.requiredPresets(for: input, configuration: config)
    let none = try source.requiredPresets(for: file([[0xc9, 16], [0x99, 38, 90], [0xc9, 26], [0x99, 40, 90]]),
                                          configuration: config)
    #expect(all.contains(extra) && all.contains(machine))
    #expect(!none.contains(extra) && !none.contains(machine))
    let prepared = try source.preparing(for: input, configuration: config)
    let live = try LiveInstrument(prepared: prepared, sampleRate: 44_000, configuration: config)
    var samples = [Float](repeating: 0, count: 2 * 439)
    var sounded = false
    for b in messages {
        full.send(b)
        expected.send(b)
        #expect(live.send(b[0], b[1], b.count > 2 ? b[2] : 0))
        samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
        let pcm = expected.render(frames: 439)
        #expect(full.render(frames: 439) == pcm)
        #expect(samples == pcm)
        sounded = sounded || peak(pcm) > 0
    }
    #expect(sounded && live.overruns == 0)
}
