// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

enum Wire {
    static func gs(_ addressAndData: [UInt8], id: UInt8 = 0x10) -> [UInt8] {
        let checksum = (0 &- addressAndData.reduce(0, &+)) & 0x7f
        return [0xf0, 0x41, id, 0x42, 0x12] + addressAndData + [checksum, 0xf7]
    }
    static func xg(_ addressAndData: [UInt8], id: UInt8 = 0x10) -> [UInt8] {
        [0xf0, 0x43, id, 0x4c] + addressAndData + [0xf7]
    }
    static let gsReset = gs([0x40, 0, 0x7f, 0])
    static let xgOn = xg([0, 0, 0x7e, 0])
    static let gm: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 1, 0xf7]

    static func select(_ msb: UInt8, _ lsb: UInt8, _ pc: UInt8, channel: UInt8 = 0) -> [UInt8] {
        [0xb0 | channel, 0, msb, 32, lsb, 0xc0 | channel, pc]
    }

    static func patch(_ bank: Int, _ pc: Int, _ label: String, high: Bool = false) -> Fixture.Patch {
        Fixture.Patch(name: label, bank: bank, program: pc, zones: high ? Fixture.high.zones : Fixture.piano.zones)
    }

    // Only synthetic waveforms. Intentionally put conflicting GS/XG labels
    // at the same numeric addresses to exercise the layout detection.
    static func combined() throws -> SoundFont {
        try Fixture.bank(Fixture.sf2(patches: [
            Fixture.piano, Fixture.high, Fixture.drum,
            patch(0, 2, "Piano"), patch(0, 3, "Honky-tonk"),
            patch(0, 8, "Celesta"), patch(0, 16, "Organ"), patch(0, 33, "Bass"),
            patch(1, 0, "Other piano"), patch(1, 2, "001:002 EP"),
            patch(2, 0, "Piano 1d", high: true), patch(2, 33, "Jazz Bass"),
            patch(8, 0, "Upright"), patch(8, 3, "Honky-tonk 2", high: true),
            patch(8, 4, "Sub-capital"), patch(8, 120, "Later SFX"),
            patch(10, 4, "Later piano", high: true), patch(16, 0, "Piano 16"),
            patch(64, 0, "Sfx_Test"), patch(64, 16, "Organ 2"),
            patch(64, 33, "Sfx_Storm", high: true), patch(125, 16, "Sfx_Click"),
            patch(126, 0, "XG SFX 1"), patch(126, 1, "XG SFX 2", high: true),
            patch(128, 8, "Room"), patch(128, 25, "Analog", high: true),
            patch(128, 100, "XG Standard", high: true), patch(128, 104, "XG Analog")
        ]))
    }
}

@Test func gsMapsAndOriginalFallbackAreDifferent() throws {
    let synth = try Synthesizer(soundFont: Wire.combined())
    synth.send(Wire.gsReset)
    for (lsb, map, bank, pc): (UInt8, MIDIProfile, UInt16, UInt16) in [
        (0, .sc88Pro, 8, 3), (1, .sc55Map, 0, 3), (2, .sc88, 8, 0), (3, .sc88Pro, 8, 3)
    ] {
        synth.send(Wire.select(8, lsb, 3))
        #expect(synth.selection()?.map == map)
        #expect(synth.selection()?.target == SoundFontAddress(bank: bank, program: pc))
    }
    synth.send(Wire.select(16, 1, 0))
    #expect(synth.selection()?.target?.bank == 2)
    synth.send(Wire.select(1, 3, 0)) // An SF2 preset exists, but the GS tone does not.
    #expect(synth.selection()?.resolution == .retained)
    #expect(synth.selection()?.reason == .unknownProgram)
    #expect(synth.selection()?.target?.bank == 2)
    synth.send(Wire.select(126, 1, 0))
    #expect(synth.selection()?.target?.bank == 0)
    #expect(synth.selection()?.resolution == .fallback)
    #expect(synth.selection()?.reason == .conflictingPreset)

    try synth.configure(.init(profile: .sc55))
    synth.send(Wire.gsReset + Wire.select(10, 3, 4))
    #expect(synth.selection()?.map == .sc55)
    #expect(synth.selection()?.target == SoundFontAddress(bank: 8, program: 4))
    #expect(synth.selection()?.resolution == .fallback)
    synth.send([0xc0, 8])
    #expect(synth.selection()?.target == SoundFontAddress(bank: 0, program: 8))
    synth.send(Wire.select(8, 0, 120))
    #expect(synth.selection()?.resolution == .silent)
    synth.send([0x90, 69, 105])
    #expect(synth.activeVoices == 0)
}

@Test func xgSeparatesVoicesAndKeepsLastValidKit() throws {
    let s = try Synthesizer(soundFont: Wire.combined())
    s.send(Wire.xgOn)
    for (msb, lsb, pc, type, bank, number): (UInt8, UInt8, UInt8, MIDIToneKind, UInt16, UInt16) in [
        (0, 64, 33, .melodic, 2, 33), (64, 0, 33, .sfx, 64, 33),
        (0, 64, 16, .melodic, 64, 16), (64, 0, 16, .sfx, 125, 16),
        (0, 64, 0, .melodic, 0, 0), (0, 1, 2, .melodic, 0, 2),
        (126, 0, 0, .sfxKit, 126, 0), (126, 0, 1, .sfxKit, 126, 1),
        (127, 0, 0, .drum, 128, 100), (127, 0, 25, .drum, 128, 104)
    ] {
        s.send(Wire.select(msb, lsb, pc))
        #expect(s.selection()?.kind == type)
        #expect(s.selection()?.target == SoundFontAddress(bank: bank, program: number))
    }
    s.send(Wire.select(127, 0, 60))
    #expect(s.selection()?.resolution == .retained)
    #expect(s.selection()?.target?.program == 104)
    s.send(Wire.select(64, 0, 2))
    #expect(s.selection()?.target == nil)
    #expect(s.selection()?.resolution == .silent)
    s.send(Wire.select(0, 0, 0))
    #expect(s.selection()?.target?.bank == 0)
    s.send(Wire.select(127, 0, 60))
    #expect(s.selection()?.target?.program == 104)
    s.send(Wire.select(0, 0, 0, channel: 9))
    #expect(s.selection(channel: 9)?.kind == .drum)
}

@Test func genericBanksAndExactSelectionBypassAliases() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(64, 33, "Melodic"), Wire.patch(8192, 33, "Effect"),
        Wire.patch(126, 1, "Ordinary"), Wire.patch(128, 100, "Unrelated"), Fixture.drum
    ]))
    s.send(Wire.xgOn + Wire.select(0, 64, 33))
    #expect(s.selection()?.target?.bank == 64)
    s.send(Wire.select(64, 0, 33))
    #expect(s.selection()?.target?.bank == 8192)
    s.send(Wire.select(126, 0, 1))
    #expect(s.selection()?.target == nil)
    s.send(Wire.select(127, 0, 0))
    #expect(s.selection()?.target?.program == 0)
    #expect(s.select(bank: 126, program: 1))
    #expect(s.selection()?.resolution == .direct)
    #expect(s.selection()?.reason == nil)
    #expect(!s.select(bank: 0, program: 0, channel: 16))
    #expect(s.selection(channel: 16) == nil)
}

@Test func configurationRoundTripsAndIsAtomic() throws {
    let bank = try Wire.combined()
    let json = """
    {"profile":"sc88Pro","deviceNumber":3,"mappings":[
      {"map":"sc55Map","variation":8,"program":3,"target":{"bank":0,"program":1}},
      {"map":"xg","kind":"sfx","program":33,"target":null}
    ]}
    """
    let config = try JSONDecoder().decode(MIDIConfiguration.self, from: Data(json.utf8))
    let encoded = try JSONEncoder().encode(config)
    #expect(try JSONDecoder().decode(MIDIConfiguration.self, from: encoded) == config)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    s.send(Wire.select(8, 1, 3) + [0x90, 69, 100])
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 1))
    #expect(s.selection()?.resolution == .rule)
    let old = s.selection()
    let rule = config.mappings[0]
    for invalid in [
        MIDIConfiguration(deviceNumber: 16),
        .init(mappings: [rule, rule]),
        .init(mappings: [.init(map: .xg, program: 128, target: nil)]),
        .init(mappings: [.init(map: .gm, kind: .sfx, program: 1, target: nil)]),
        .init(mappings: [.init(map: .sc88, program: 1, target: .init(bank: 500, program: 0))])
    ] {
        #expect(throws: NeiroError.self) { try s.configure(invalid) }
        #expect(s.selection() == old)
        #expect(s.activeVoices == 1)
    }
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(MIDIMapping.self, from: Data(#"{"map":"xg","program":4}"#.utf8))
    }
    s.send(Wire.xgOn)
    #expect(s.selection() == old) // Different device.
    s.send(Wire.xg([0, 0, 0x7e, 0], id: 0x13) + Wire.select(64, 0, 33))
    #expect(s.selection()?.target == nil)
    #expect(s.selection()?.resolution == .rule)
    s.reset()
    s.send(Wire.select(8, 1, 3))
    #expect(s.selection() == old)
    #expect(s.configuration == config)
}

@Test func cMappingValidationAndOwnership() throws {
    try Fixture.withFile(Fixture.sf2()) { url in
        let bank = try #require(neiro_bank_open(url.path, nil, 0))
        let s = try #require(neiro_synth_create(bank, 48000, 8))
        neiro_bank_free(bank)
        defer { neiro_synth_free(s) }
        var rule = NeiroMappingRule(map: UInt8(NEIRO_XG.rawValue), kind: UInt8(NEIRO_MELODIC.rawValue),
                                    variation: 0, program: 0, bank: 0, preset: 1, silent: 0)
        #expect(neiro_synth_configure(s, NEIRO_XG.rawValue, 0, &rule, 1) == 1)
        rule.preset = 77
        #expect(neiro_synth_configure(s, NEIRO_XG.rawValue, 0, &rule, 1) == 0)
        #expect(neiro_synth_configure(s, NEIRO_XG.rawValue, 0, nil, 1) == 0)
        #expect(neiro_synth_configure(s, 999, 0, nil, 0) == 0)
        neiro_synth_reset(s)
        var info = NeiroSelection()
        #expect(neiro_synth_selection(s, 0, &info) != 0)
        #expect(info.has_preset == 1 && info.preset == 1)
        #expect(info.resolution == NEIRO_RULE.rawValue)
        #expect(neiro_synth_selection(s, 32, &info) == 0)
        #expect(neiro_synth_selection(s, 0, nil) == 0)
    }
}

@Test func missingMelodiesNeverFallThroughToPercussionOrEffects() throws {
    let onlyKits = try Fixture.synth(Fixture.sf2(patches: [
        Wire.patch(64, 0, "Sfx_Click"), Wire.patch(126, 0, "XG SFX"), Fixture.drum
    ]))
    for mode in [Wire.gm, Wire.gsReset, Wire.xgOn] {
        onlyKits.send(mode + [0xc0, 4, 0x90, 69, 100])
        #expect(onlyKits.selection()?.resolution == .silent)
        #expect(onlyKits.activeVoices == 0)
        onlyKits.send([0x99, 69, 100])
        #expect(onlyKits.activeVoices == 1)
    }
    let config = MIDIConfiguration(profile: .xg, mappings: [
        .init(map: .xg, kind: .sfx, program: 0, target: .init(bank: 0, program: 1))
    ])
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: config)
    s.send(Wire.select(64, 0, 0))
    #expect(s.selection()?.resolution == .rule)
    for msb: UInt8 in [1, 63, 65, 125] {
        s.send(Wire.select(msb, 0, 0) + [0x90, 69, 120])
        #expect(s.selection()?.resolution == .silent)
        #expect(s.selection()?.reason == .unusedMSB)
        #expect(s.activeVoices == 0)
    }
}

@Test func xgMissingBankAndMissingVoiceAreDistinct() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(45, 1, "Variation"),
        Wire.patch(50, 0, "Another variation")
    ]))
    s.send(Wire.xgOn + Wire.select(0, 45, 1))
    #expect(s.selection()?.target?.bank == 45)
    s.send(Wire.select(0, 119, 1))
    #expect(s.selection()?.target?.bank == 45)
    #expect(s.selection()?.resolution == .fallback)
    #expect(s.selection()?.reason == .unknownBank)
    s.send(Wire.select(0, 50, 1))
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 1))
    #expect(s.selection()?.resolution == .fallback)
    #expect(s.selection()?.reason == .missingPreset)
}

@Test func gsReceiveBankLSBAndRhythmReturnToBankZero() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88Pro))
    s.send(Wire.select(8, 1, 3))
    #expect(s.selection()?.map == .sc55Map)
    s.send(Wire.gs([0x40, 0x11, 0x24, 0]) + Wire.select(8, 2, 3))
    #expect(s.selection()?.map == .sc88Pro)
    #expect(s.selection()?.lsb == 0)
    s.send(Wire.gs([0x40, 0x11, 0x15, 1]) + [0xc0, 25])
    #expect(s.selection()?.target == .init(bank: 128, program: 25))
    s.send(Wire.select(4, 0, 8))
    #expect(s.selection()?.resolution == .retained)
    #expect(s.selection()?.reason == .drumBank)
    #expect(s.selection()?.target == .init(bank: 128, program: 25))
    s.send(Wire.gs([0x40, 0x11, 0x15, 0]))
    #expect(s.selection()?.target == .init(bank: 0, program: 0))
}
