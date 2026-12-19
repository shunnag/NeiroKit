// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private func vlFallbackConfig(_ profile: MIDIProfile = .xg) -> MIDIConfiguration {
    var config = MIDIConfiguration(profile: profile)
    config.useGMForMissingVL = true
    return config
}

@Test func vlEmptyVariationsReferOnlyToTheirDedicatedBaseBank() throws {
    let dedicated = (81 << 7) | 112
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 73, "GM Flute"), Wire.patch(dedicated, 73, "VL Flute"),
        Wire.patch(dedicated, 66, "VL Tenor"), Wire.patch(dedicated, 96, "VL Lead"),
        Wire.patch(dedicated + 6, 73, "Exact override")
    ]))
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        // A known variation absent in this bank is not a table hole.
        s.send(Wire.select(81, 115, 73))
        #expect(s.selection()?.target == nil)
        s.send(Wire.select(81, 119, 66))
        #expect(s.selection()?.target == nil)
        s.send(Wire.select(81, 116, 73))
        let empty = try #require(s.selection())
        #expect(empty.msb == 81 && empty.lsb == 116 && empty.program == 73)
        #expect(empty.resolution == .fallback && empty.reason == .unknownProgram)
        #expect(empty.target?.bank == UInt16(dedicated))
        s.send(Wire.select(81, 118, 73))
        #expect(s.selection()?.target?.bank == UInt16(dedicated + 6))
        #expect(s.selection()?.resolution == .exact)
        s.send(Wire.select(81, 119, 96))
        #expect(s.selection()?.target?.bank == UInt16(dedicated))
        s.send(Wire.select(97, 116, 73))
        #expect(s.selection()?.target == .init(bank: 0, program: 73))
    }
}

@Test func vlOptionalGMSubstitutionsCoverFactoryAddressesAndLeaveUserSlotsAlone() throws {
    let patches = (0..<128).map { Wire.patch(0, $0, "GM \($0)") }
    let bank = try Fixture.bank(Fixture.sf2(patches: patches))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    let requests: [(UInt8, UInt8, UInt8, UInt16)] = [
        (33, 0, 27, 32), (33, 0, 57, 7), (33, 0, 64, 118), (33, 1, 4, 56),
        (33, 1, 81, 66), (33, 1, 108, 78), (81, 112, 73, 73), (81, 113, 81, 81),
        (81, 112, 96, 84), (81, 112, 125, 118)
    ]
    for (msb, lsb, pc, _) in requests {
        s.send(Wire.select(msb, lsb, pc))
        #expect(s.selection()?.target == nil)
    }
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        try s.configure(vlFallbackConfig(profile))
        s.reset()
        s.send(Wire.xgOn)
        for (msb, lsb, pc, target) in requests {
            s.send(Wire.select(msb, lsb, pc))
            let pick = try #require(s.selection())
            #expect(pick.map == profile && pick.kind == .vl && pick.msb == msb && pick.lsb == lsb)
            #expect(pick.program == pc && pick.target == .init(bank: 0, program: target))
            #expect(pick.resolution == .fallback && pick.reason == .missingPreset)
        }
        for lsb: UInt8 in 0...3 {
            for pc: UInt8 in 0...127 {
                s.send(Wire.select(33, lsb, pc))
                #expect((s.selection()?.target != nil) == (lsb < 2))
            }
        }
        for lsb: UInt8 in 112...119 {
            var mapped = 0
            for pc: UInt8 in 0...127 {
                s.send(Wire.select(81, lsb, pc))
                if s.selection()?.target != nil { mapped += 1 }
            }
            #expect(mapped == 62)
        }
        s.send(Wire.select(97, 112, 96))
        #expect(s.selection()?.target == .init(bank: 0, program: 96))
    }
    try s.configure(.init(profile: .xg))
    s.send(Wire.select(81, 112, 73))
    #expect(s.selection()?.target == nil)
}

@Test func vlDedicatedAndManualDestinationsOverrideApproximations() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Wire.patch(0, 56, "Trumpet"), Wire.patch(0, 73, "Flute"),
        Wire.patch(33 << 7 | 1, 4, "Board"), Wire.patch(81 << 7 | 112, 73, "Native")
    ]))
    var config = vlFallbackConfig()
    let s = try Synthesizer(soundFont: bank, configuration: config)
    s.send(Wire.select(33, 1, 4))
    #expect(s.selection()?.resolution == .exact)
    s.send(Wire.select(81, 112, 73))
    #expect(s.selection()?.resolution == .exact)
    s.send(Wire.select(81, 112, 26))
    #expect(s.selection()?.target == nil)
    let high = SoundFontAddress(bank: 0, program: 1)
    config.mappings = [
        .init(map: .xg, kind: .vl, variation: 1, program: 4, target: nil),
        .init(map: .xg, kind: .vl, variation: 112, program: 73, target: high),
        .init(map: .xg, kind: .vl, variation: 119, program: 73, target: nil),
        .init(map: .xg, kind: .vl, variation: 3, program: 0, target: high),
        .init(map: .xg, program: 56, target: nil),
        .init(map: .xg, program: 26, target: high)
    ]
    try s.configure(config)
    for request in [Wire.select(33, 1, 4), Wire.select(81, 119, 73), Wire.select(81, 112, 56)] {
        s.send(request)
        #expect(s.selection()?.target == nil)
        #expect(s.selection()?.resolution == .rule)
    }
    for request in [Wire.select(81, 112, 73), Wire.select(81, 116, 73),
                    Wire.select(33, 3, 0), Wire.select(81, 112, 26)] {
        s.send(request)
        #expect(s.selection()?.target == high)
        #expect(s.selection()?.resolution == .rule)
    }
}

@Test func vlOptionRoundTripsWithoutChangingLegacyJSONOrReceiverState() throws {
    let legacy = Data(#"{"profile":"xg","deviceNumber":3,"mappings":[]}"#.utf8)
    var config = try JSONDecoder().decode(MIDIConfiguration.self, from: legacy)
    #expect(!config.useGMForMissingVL)
    let encoded = try JSONEncoder().encode(config)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("useGMForMissingVL"))
    config.useGMForMissingVL = true
    let persisted = try JSONEncoder().encode(config)
    #expect(try JSONDecoder().decode(MIDIConfiguration.self, from: persisted) == config)
    let bad = Data(#"{"useGMForMissingVL":"false"}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(MIDIConfiguration.self, from: bad) }
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 56, "Trumpet")]))
    let s = try Synthesizer(soundFont: bank, configuration: config)
    s.send(Wire.select(33, 1, 4) + [0xb0, 32, 117])
    let saved = try s.snapshot()
    #expect(s.selection()?.target?.program == 56)
    let r = try Synthesizer(soundFont: bank)
    try r.restore(saved)
    #expect(r.selection()?.target == nil)
    try r.configure(config)
    try r.restore(saved)
    #expect(r.selection() == s.selection())
    #expect(try r.snapshot() == saved)
    let events: [UInt8] = [0xb0, 0, 81, 0xc0, 56, 0x90, 69, 110]
    s.send(events)
    r.send(events)
    #expect(s.selection()?.lsb == 117)
    #expect(r.selection() == s.selection())
    #expect(r.render(frames: 951) == s.render(frames: 951))
}

@Test func vlFallbackPreparationAddsOnlyTheRequiredVoiceAndMatchesLivePlayback() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(0, 56, "Trumpet", high: true),
        Wire.patch(0, 73, "Flute")
    ]))
    let events: [MIDIFile.Event] = [
        .init(time: 0, bytes: Wire.xgOn, port: 0),
        .init(time: 0, bytes: Wire.select(33, 1, 4), port: 0),
        .init(time: 0, bytes: [0x90, 69, 119], port: 0)
    ]
    let file = try MIDIFile(events: events, duration: 0.02)
    let config = vlFallbackConfig(.automatic)
    let trumpet = SoundFontAddress(bank: 0, program: 56)
    let plain = try bank.requiredPresets(for: file)
    let alt = try bank.requiredPresets(for: file, configuration: config)
    #expect(!plain.contains(trumpet))
    #expect(Set(alt).subtracting(plain) == [trumpet])
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let reference = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    for e in events { reference.send(e.bytes) }
    #expect(live.sendSystemExclusive(Wire.xgOn))
    #expect(live.send(0xb0, 0, 33))
    #expect(live.send(0xb0, 32, 1))
    #expect(live.send(0xc0, 4))
    #expect(live.send(0x90, 69, 119))
    var actual = [Float](repeating: .nan, count: 1_310)
    actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    #expect(actual.contains { $0 != 0 })
    #expect(actual == reference.render(frames: 655))
    #expect(live.overruns == 0)
}

@Test func vlCOptionsAreAtomicAndLegacyConfigureRestoresDefaults() throws {
    let sf = Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 56, "Trumpet")])
    let bank = try #require(sf.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(bank) }
    let s = try #require(neiro_synth_create(bank, 48_000, 8))
    defer { neiro_synth_free(s) }
    var error = NeiroErrorInfo()
    let profile = NEIRO_XG.rawValue
    let gm = UInt32(NEIRO_VL_GM_FALLBACK.rawValue)
    let pick = Wire.select(33, 1, 4)
    func chosen() -> Bool {
        var result = NeiroSelection()
        return neiro_synth_selection(s, 0, &result) == 1 && result.has_preset != 0 && result.preset == 56
    }
    #expect(neiro_synth_configure_options(nil, profile, 0, nil, 0, gm, &error) == 0)
    #expect(error.code == NEIRO_ERROR_ARGUMENT)
    for legacy in [false, true] {
        #expect(neiro_synth_configure_options(s, profile, 0, nil, 0, gm, &error) == 1)
        #expect(error.code == NEIRO_OK)
        neiro_synth_send(s, pick, pick.count)
        #expect(chosen())
        #expect(neiro_synth_configure_options(s, profile, 0, nil, 0, gm | 2, &error) == 0)
        #expect(error.code == NEIRO_ERROR_ARGUMENT)
        #expect(chosen())
        #expect(neiro_synth_configure_options(s, profile, 0, nil, 1, 0, &error) == 0)
        #expect(chosen())
        neiro_synth_reset(s)
        neiro_synth_send(s, pick, pick.count)
        #expect(chosen())
        let reset = legacy ? neiro_synth_configure(s, profile, 0, nil, 0)
                           : neiro_synth_configure_ex(s, profile, 0, nil, 0, &error)
        #expect(reset == 1)
        neiro_synth_send(s, pick, pick.count)
        #expect(!chosen())
    }
}
