// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func keyboard(_ profile: MIDIProfile = .xgLite) throws -> Synthesizer {
    let s = try Fixture.synth()
    try s.configure(.init(profile: profile))
    return s
}

private let keys: [UInt8] = [0xb0, 91, 0, 0x90, 69, 100]
private func masterTune(_ msb: UInt8, _ lsb: UInt8, id: UInt8 = 0x10, check: UInt8 = 0) -> [UInt8] {
    [0xf0, 0x43, id, 0x27, 0x30, 0, 0, msb, lsb, check, 0xf7]
}

@Test func liteAddressSets() throws {
    // Independent checksums of the voice and kit addresses in the two
    // manuals, including shared XG variations from the panel pages and
    // the complete bank of 128 basic GM programs.
    for (profile, count, checksum): (MIDIProfile, Int, UInt64) in [
        (.xgLite, 388, 0x9669e3d057af9f8f), (.xgLiteExtended, 507, 0xd06ea4a4a5e95ee0)
    ] {
        let s = try keyboard(profile)
        var hash: UInt64 = 14695981039346656037
        var found = 0
        for msb: UInt8 in [0, 64, 126, 127] {
            for lsb: UInt8 in 0...(msb == 0 ? 127 : 0) {
                for program: UInt8 in 0...127 {
                    s.send(Wire.select(msb, lsb, program))
                    guard let r = s.selection(), r.map == profile else {
                        Issue.record("Wrong map for \(msb)/\(lsb)/\(program)")
                        return
                    }
                    if r.reason == .unknownBank || r.reason == .unknownProgram { continue }
                    found += 1
                    for value in [msb, lsb, program] {
                        hash = (hash ^ UInt64(value)) &* 1099511628211
                    }
                }
            }
        }
        #expect(found == count)
        #expect(hash == checksum)
    }
}

@Test func litePanelVoicesSharedWithXG() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 107, "Koto"), Wire.patch(96, 107, "Taisho-k", high: true),
        Wire.patch(0, 104, "Sitar"), Wire.patch(96, 104, "Tambra", high: true),
        Wire.patch(0, 111, "Shanai"), Wire.patch(97, 111, "Hichiriki", high: true)
    ]))
    for profile in [MIDIProfile.xgLite, .xgLiteExtended] {
        try s.configure(.init(profile: profile))
        s.send(Wire.xgOn + Wire.select(0, 96, 107))
        #expect(s.selection()?.map == profile)
        #expect(s.selection()?.target == SoundFontAddress(bank: 96, program: 107))
        #expect(s.selection()?.resolution == .exact)
        s.send(keys)
        #expect(peak(s.render(frames: 512)) > 0)
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(s.selection()?.target == SoundFontAddress(bank: 96, program: 107))
        for (lsb, pc): (UInt8, UInt8) in [(96, 104), (97, 111)] {
            s.send(Wire.select(0, lsb, pc))
            let hasVoice = profile == .xgLiteExtended
            #expect(s.selection()?.target?.bank == (hasVoice ? UInt16(lsb) : 0))
            #expect(s.selection()?.reason == (hasVoice ? nil : .unknownProgram))
        }
    }
}

@Test func litePanelMissingPresetAndManualRule() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 107, "Koto"), Wire.patch(96, 106, "Unlisted")
    ]))
    for profile in [MIDIProfile.xgLite, .xgLiteExtended] {
        try s.configure(.init(profile: profile))
        s.send(Wire.select(0, 96, 107))
        #expect(s.selection()?.reason == .missingPreset)
        #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 107))
        s.send(Wire.select(0, 96, 106))
        #expect(s.selection()?.reason == .unknownProgram)
        let custom = SoundFontAddress(bank: 96, program: 106)
        try s.configure(.init(profile: profile, mappings: [
            .init(map: profile, variation: 96, program: 107, target: custom)
        ]))
        s.send(Wire.select(0, 96, 107))
        #expect(s.selection()?.target == custom)
        #expect(s.selection()?.resolution == .rule)
    }
}

@Test func liteHonorsExplicitOverridesBeforeTheVoiceList() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(64, 4, "EP"),
        Wire.patch(8192, 2, "SFX"), Wire.patch(126 << 7, 112, "FX kit"),
        Wire.patch(127 << 7, 58, "Kit"), Wire.patch(1, 0, "Variation")
    ]))
    for profile in [MIDIProfile.xgLite, .xgLiteExtended] {
        let extended = profile == .xgLiteExtended
        try s.configure(.init(profile: profile))
        s.send(Wire.select(0, 64, 4))
        #expect(s.selection()?.target?.bank == (extended ? 64 : 0))
        #expect(s.selection()?.reason == (extended ? nil : .unknownProgram))
        s.send(Wire.select(0, 1, 0) + Wire.select(0, 127, 0))
        #expect(s.selection()?.target?.bank == 1)
        #expect(s.selection()?.reason == .unknownBank)
        s.send(Wire.select(64, 0, 2))
        #expect(s.selection()?.reason == .unknownProgram)
        s.send(Wire.select(126, 0, 112))
        #expect(s.selection()?.target?.bank == (extended ? nil : 16128))
        s.send(Wire.select(127, 0, 58))
        #expect(s.selection()?.target?.bank == (extended ? 16256 : 128))
        s.send(Wire.select(126, 0, 112, channel: 9))
        #expect(s.selection(channel: 9)?.kind == .sfxKit)

        let target = SoundFontAddress(bank: 0, program: 1)
        let config = MIDIConfiguration(profile: profile, mappings: [
            .init(map: profile, kind: .sfx, program: 2, target: target),
            .init(map: profile, kind: .sfxKit, program: 1, target: nil),
            .init(map: profile, variation: 64, program: 4, target: target)
        ])
        try s.configure(JSONDecoder().decode(MIDIConfiguration.self, from: JSONEncoder().encode(config)))
        for request in [Wire.select(0, 64, 4), Wire.select(64, 0, 2)] {
            s.send(request)
            #expect(s.selection()?.resolution == .rule)
            #expect(s.selection()?.target == target)
        }
        s.send(Wire.select(126, 0, 1))
        #expect(s.selection()?.resolution == .rule)
        #expect(s.selection()?.target == nil)
        s.send(Wire.select(23, 0, 2))
        #expect(s.selection()?.reason == .unusedMSB)
    }
}

@Test func liteSystemOnAndYamahaMasterTuning() throws {
    for profile in [MIDIProfile.xgLite, .xgLiteExtended] {
        let s = try keyboard(profile)
        s.send(Wire.xgOn + masterTune(12, 0, id: 0x1f, check: 59) + [0xb0, 7, 0] + Wire.gm)
        #expect(s.selection()?.map == profile)
        s.send(keys)
        let tuned = frequency(s.render(frames: 8800))
        #expect(abs(tuned - 440 * exp2(50.0 / 1200)) < 1)
        s.send(0xff)
        #expect(s.activeVoices == 1)
        s.send(Wire.xgOn + keys)
        #expect(abs(frequency(s.render(frames: 8800)) - tuned) < 1)
        s.send(Wire.xg([0, 0, 0x7f, 0]) + keys)
        #expect(abs(frequency(s.render(frames: 8800)) - 440) < 1)
        s.send(Wire.gsReset)
        #expect(s.selection()?.map == .sc88Pro)
        s.send(Wire.xgOn)
        #expect(s.selection()?.map == profile)
        s.send(masterTune(4, 0) + keys)
        #expect(abs(frequency(s.render(frames: 8800)) - 440 * exp2(-50.0 / 1200)) < 1)
    }
    let s = try keyboard(.gm)
    s.send(masterTune(4, 0) + keys)
    #expect(abs(frequency(s.render(frames: 8800)) - 440) < 1)
}

@Test func liteReceiveChart() throws {
    let a = try keyboard(), b = try keyboard()
    let master: [UInt8] = [0xf0, 0x7f, 0x7f, 4, 1]
    a.send(master + [0, 79, 0xf7])
    b.send(master + [127, 79, 0xf7])
    let before = try b.snapshot()
    a.send([0xa0, 69, 110, 0xd0, 90, 0xb0, 66, 127, 67, 127, 94, 119, 99, 1, 98, 32, 122, 0])
    a.send(Wire.xg([8, 0, 0x0b, 0]) + Wire.xg([2, 1, 0x40, 5, 0]))
    #expect(try a.snapshot() == before)
    a.send(keys + [0xb0, 64, 127, 123, 0])
    b.send(keys + [0xb0, 64, 127, 0x80, 69, 0])
    #expect(a.render(frames: 3200).elementsEqual(b.render(frames: 3200)))
    for command: UInt8 in [126, 127] {
        a.send([0xb0, command, 0])
        #expect(a.activeVoices == 0)
        a.send(keys + [60, 115])
        #expect(a.activeVoices == 2)
    }
    a.send([0xb0, 120, 0])
    #expect(a.activeVoices == 0)
    a.reset()
    a.send([0xb0, 101, 0, 100, 2, 6, 76] + keys)
    #expect(abs(frequency(a.render(frames: 8800)) - 880) < 1)
}

@Test func liteEffectsRoundTripAndUseTheNearestSupportedLSB() throws {
    let s = try keyboard(), reference = try keyboard()
    let start = try s.snapshot()
    #expect(start.first == 2)
    for (address, msb, lsb, nearest): (UInt8, UInt8, UInt8, UInt8) in [
        (0, 1, 9, 16), (0, 1, 22, 23), (0, 2, 9, 7), (0, 3, 15, 16),
        (0, 4, 12, 16), (0, 4, 18, 17),
        (32, 65, 3, 2), (32, 66, 7, 0), (32, 67, 11, 8)
    ] {
        s.reset()
        reference.reset()
        s.send(Wire.xg([2, 1, address, msb, lsb]))
        reference.send(Wire.xg([2, 1, address, msb, nearest]))
        let state = try s.snapshot()
        let target = try reference.snapshot()
        #expect(state == target, "Address \(address), effect \(msb)/\(lsb) → \(nearest)")
        #expect(state != start)
        reference.reset()
        try reference.restore(state)
        let phrase: [UInt8] = [0xb0, 91, 127, 93, 127, 0x90, 69, 100]
        s.send(phrase)
        reference.send(phrase)
        #expect(s.render(frames: 6500).elementsEqual(reference.render(frames: 6500)))
    }
    s.reset()
    s.send(Wire.xg([2, 1, 0, 5, 0]) + Wire.xg([2, 1, 32, 68, 0]))
    reference.reset()
    reference.send(Wire.xg([2, 1, 0, 0, 0]) + Wire.xg([2, 1, 32, 0, 0]))
    let saved = try s.snapshot()
    #expect(saved == (try reference.snapshot()))
}
