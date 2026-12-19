// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let sgPick = Wire.select(82, 0, 20)
private let sgChoir = SoundFontAddress(bank: 0, program: 52)
private let sgRule = MIDIMapping(map: .xg, kind: .sg, program: 20, target: sgChoir)

private func sgBank(packed: Bool = false) throws -> SoundFont {
    var patches = [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(0, 20, "Organ"),
        Wire.patch(0, 52, "Choir", high: true), Wire.patch(1, 0, "Variation")
    ]
    if packed { patches.append(Wire.patch(82 << 7, 20, "SG")) }
    return try Fixture.bank(Fixture.sf2(patches: patches))
}

@Test func sgLeavesAbsentBoardSilentAndDoesNotBorrowAnotherNamespace() throws {
    let bank = try sgBank()
    var config = MIDIConfiguration(mappings: [
        .init(map: .xg, kind: .sfx, program: 20, target: sgChoir),
        .init(map: .xg, kind: .vl, program: 20, target: sgChoir),
        .init(map: .xg, program: 20, target: sgChoir)
    ])
    config.useGMForMissingVL = true
    config.extendMelodicRange = true
    let s = try Synthesizer(soundFont: bank, configuration: config)
    s.send(Wire.xgOn + Wire.select(0, 1, 0) + sgPick + [0x90, 69, 119])
    let v = try #require(s.selection())
    #expect(v.map == .xg && v.kind == .sg && v.program == 20)
    #expect(v.msb == 82 && v.lsb == 0)
    #expect(v.target == nil && v.resolution == .silent && v.reason == .missingPreset)
    #expect(s.activeVoices == 0)
    #expect(s.noteTarget(key: 69, velocity: 119) == nil)
    s.send(Wire.select(0, 127, 0))
    #expect(s.selection()?.target == .init(bank: 1, program: 0))
    for msb: UInt8 in [64, 33, 0] {
        s.send(Wire.select(msb, 0, 20))
        #expect(s.selection()?.target == sgChoir)
    }
}

@Test func sgPackedAndOverriddenAddressesAreOnlyForFullXG() throws {
    let bank = try sgBank(packed: true)
    let packed = SoundFontAddress(bank: 82 << 7, program: 20)
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(sgPick)
    #expect(s.selection()?.resolution == .exact && s.selection()?.target == packed)
    for target: SoundFontAddress? in [sgChoir, nil] {
        let rule = MIDIMapping(map: .xg, kind: .sg, program: 20, target: target)
        let config = MIDIConfiguration(profile: .xg, mappings: [rule])
        let bytes = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(MIDIConfiguration.self, from: bytes) == config)
        try s.configure(config)
        s.send(sgPick)
        #expect(s.selection()?.resolution == .rule && s.selection()?.target == target)
        s.send(Wire.select(82, 0, 21))
        #expect(s.selection()?.reason == .missingPreset)
        s.send(Wire.select(82, 1, 20))
        #expect(s.selection()?.reason == .unusedMSB)
    }
    for profile in [MIDIProfile.xgLite, .xgLiteExtended] {
        try s.configure(.init(profile: profile, mappings: [sgRule]))
        s.send(Wire.xgOn + sgPick)
        #expect(s.selection()?.map == profile && s.selection()?.reason == .unusedMSB)
        #expect(s.selection()?.target == nil)
    }
}

@Test func sgMappingValidationAgreesAcrossSwiftAndC() throws {
    #expect(NEIRO_VL.rawValue == 4 && NEIRO_SG.rawValue == 5)
    let sf = Fixture.sf2(patches: [Fixture.piano])
    let font = try Fixture.bank(sf)
    let bank = try #require(sf.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(bank) }
    let s = try #require(neiro_synth_create(bank, 48_000, 8))
    defer { neiro_synth_free(s) }
    var r = NeiroMappingRule()
    r.map = UInt8(NEIRO_XG.rawValue)
    r.kind = UInt8(NEIRO_SG.rawValue)
    r.program = 20
    let profile = NEIRO_XG.rawValue
    var info = NeiroErrorInfo()
    #expect(neiro_synth_configure_ex(s, profile, 0, &r, 1, &info) == 1)
    neiro_synth_send(s, sgPick, sgPick.count)
    for (map, v): (MIDIProfile, UInt8) in [(.automatic, 0), (.gm, 0), (.sc88Pro, 0),
                                           (.xgLite, 0), (.xgLiteExtended, 0), (.xg, 1)] {
        let rule = MIDIMapping(map: map, kind: .sg, variation: v, program: 20, target: nil)
        let config = MIDIConfiguration(mappings: [rule])
        #expect(throws: NeiroError.self) { try config.validate(for: font) }
        r.map = UInt8(try #require(MIDIProfile.allCases.firstIndex(of: map)))
        r.variation = v
        #expect(neiro_synth_configure_ex(s, profile, 0, &r, 1, &info) == 0)
        #expect(info.code == NEIRO_ERROR_RULE)
        var current = NeiroSelection()
        #expect(neiro_synth_selection(s, 0, &current) == 1)
        #expect(current.kind == r.kind && current.has_preset != 0 && current.preset == 0)
    }
}

@Test func sgPreparedUsesTheChosenMelodyInFileAndLivePlayback() throws {
    let bank = try sgBank()
    let listen: [UInt8] = [0x90, 69, 119]
    let sequence = [Wire.xgOn, sgPick, listen]
    let events: [MIDIFile.Event] = sequence.map { .init(time: 0, bytes: $0, port: 0) }
    let file = try MIDIFile(events: events, duration: 0.02)
    let config = MIDIConfiguration(mappings: [sgRule])
    let plain = try bank.requiredPresets(for: file)
    let mapped = try bank.requiredPresets(for: file, configuration: config)
    #expect(!plain.contains(sgChoir))
    #expect(Set(mapped).subtracting(plain) == [sgChoir])
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let filePlayer = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    for e in events { filePlayer.send(e.bytes) }
    let reference = try Synthesizer(soundFont: bank, sampleRate: 48_000)
    reference.send(Wire.xgOn + Wire.select(0, 0, 52) + listen)
    #expect(live.sendSystemExclusive(Wire.xgOn))
    #expect(live.send(0xb0, 0, 82))
    #expect(live.send(0xb0, 32, 0))
    #expect(live.send(0xc0, 20))
    #expect(live.send(0x90, 69, 119))
    for frames in [1, 31, 64, 481, 1_013] {
        var out = [Float](repeating: .nan, count: 2 * frames)
        out.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(out == filePlayer.render(frames: frames))
        #expect(out == reference.render(frames: frames))
        if frames > 64 { #expect(peak(out) > 0) }
    }
    #expect(live.overruns == 0)
}

@Test func sgSnapshotRebindsLocallyAndDoesNotOverwriteMelodicHistory() throws {
    let bank = try sgBank()
    let a = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    let b = try Synthesizer(soundFont: bank, configuration: .init(mappings: [sgRule]))
    #expect(try a.snapshot().first == 1)
    a.send(Wire.select(0, 1, 0) + sgPick)
    let saved = try a.snapshot()
    #expect(saved.first == 2 && a.selection()?.target == nil)
    try b.restore(saved)
    #expect(b.selection()?.kind == .sg && b.selection()?.target == sgChoir)
    #expect(b.selection()?.resolution == .rule)
    try a.restore(b.snapshot())
    #expect(try a.snapshot() == saved)
    b.send(Wire.select(0, 127, 0))
    #expect(b.selection()?.target == .init(bank: 1, program: 0))
    b.send(Wire.xgOn)
    #expect(try b.snapshot().first == 1)
}
