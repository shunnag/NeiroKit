// SPDX-License-Identifier: MIT
import NeiroCore
import NeiroKit
import Testing

private let gsSFX = SoundFontAddress(bank: 128, program: 56)
private let sfx1: [UInt8: UInt8] = [
    36: 48, 37: 49, 39: 50, 52: 51, 68: 79, 69: 80, 70: 81, 71: 83, 72: 84, 84: 76, 85: 77, 86: 78
]
private let sfx2: [UInt8: UInt8] = [
    37: 59, 38: 60, 39: 61, 41: 62, 52: 63, 53: 64, 54: 65, 55: 66, 56: 67, 57: 68, 58: 69,
    59: 71, 68: 52, 69: 53, 70: 54, 71: 55, 72: 56, 73: 58, 84: 73, 85: 74, 86: 75
]

private func effectsBank(_ extras: [Fixture.Patch] = [], label: String = "GS SFX Set",
                         omitting key: Int? = nil) throws -> SoundFont {
    let zones = (39...84).filter { $0 != key }.map { note in
        Fixture.Zone(generators: [(43, note * 257), (41, 0)])
    }
    let kit = Fixture.Patch(name: label, bank: 128, program: 56, zones: zones)
    return try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.drum, kit] + extras))
}

@Test func percussionMapRecognizesOnlyVerifiedSF2Layouts() throws {
    let plain = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(128, 56, "SFX")]))
    for bank in [plain, try effectsBank(label: "SFX Pad"), try effectsBank(omitting: 60)] {
        let s = try Synthesizer(soundFont: bank)
        s.send(Wire.xgOn + Wire.select(126, 0, 1))
        #expect(s.selection()?.resolution == .silent)
        #expect(s.noteTarget(key: 37, velocity: 100) == nil)
    }
    let s = try Synthesizer(soundFont: effectsBank(label: "128:056 SFX", omitting: 78))
    s.send(Wire.xgOn + Wire.select(126, 0, 0))
    #expect(s.selection()?.target == gsSFX)
    #expect(s.noteTarget(key: 85, velocity: 100)?.key == 77)
    #expect(s.noteTarget(key: 86, velocity: 100) == nil)
    s.send([0xc0, 16])
    #expect(s.selection()?.resolution == .silent)
}

@Test func percussionMapMatchesEffectsKeysAndPreservesSilence() throws {
    let bank = try effectsBank(label: "SFX")
    for font in [bank, try bank.preparing([gsSFX])] {
        let s = try Synthesizer(soundFont: font)
        for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
            for pc: UInt8 in [0, 1] {
                try s.configure(.init(profile: profile))
                s.send(Wire.select(126, 0, pc))
                #expect(s.selection()?.resolution == .fallback)
                #expect(s.selection()?.reason == .missingPreset)
                #expect(s.selection()?.target == gsSFX)
                let before = try s.snapshot()
                var expected = pc == 0 ? sfx1 : sfx2
                if profile != .xg { expected.removeValue(forKey: 73) }
                for key: UInt8 in 0...127 {
                    let target = s.noteTarget(key: key, velocity: 96)
                    #expect(target?.key == expected[key])
                    if let target {
                        #expect(target.preset == gsSFX)
                        #expect(target.velocity == 96)
                    }
                }
                #expect(s.activeVoices == 0)
                let after = try s.snapshot()
                #expect(before == after)
            }
        }
    }
}

@Test func percussionMapUsesOriginalNoteForReleasesAndEdits() throws {
    let bank = try effectsBank()
    let s = try Synthesizer(soundFont: bank)
    let control = try Synthesizer(soundFont: bank)
    s.send(Wire.xgOn + Wire.select(126, 0, 1))
    let saved = try s.snapshot()
    s.send(Wire.gm)
    try s.restore(saved)
    #expect(s.noteTarget(key: 37, velocity: 100)?.key == 59)
    control.send(Wire.xgOn)
    #expect(control.select(bank: 128, program: 56))
    #expect(control.noteTarget(key: 37, velocity: 100) == nil)
    #expect(control.noteTarget(key: 59, velocity: 100)?.key == 59)
    s.send([0x90, 37, 100])
    control.send([0x90, 59, 100])
    let first = s.render(frames: 512)
    #expect(first.contains { $0 != 0 })
    #expect(first == control.render(frames: 512))
    s.send([0x80, 59, 0])
    _ = s.render(frames: 4096)
    #expect(s.activeVoices == 1)
    s.send([0x80, 37, 0])
    _ = s.render(frames: 4096)
    #expect(s.activeVoices == 0)
    s.send(Wire.xgOn + Wire.xg([8, 0, 7, 2]) + Wire.select(126, 0, 1))
    s.send(Wire.xg([0x30, 59, 10, 0]))
    #expect(s.noteTarget(key: 37, velocity: 100)?.key == 59)
    s.send(Wire.xg([0x30, 37, 10, 0]) + [0x90, 37, 100])
    #expect(s.noteTarget(key: 37, velocity: 100) == nil)
    #expect(s.activeVoices == 0)
    s.send([0xc0, 0])
    #expect(s.noteTarget(key: 37, velocity: 100)?.key == 49)
}

@Test func percussionMapDefersToNativeKitsRulesAndDirectPlayback() throws {
    let bank = try effectsBank([Wire.patch(126, 0, "XG SFX"), Wire.patch(16128, 1, "Native")])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 0))
    #expect(s.selection()?.resolution == .alias)
    #expect(s.noteTarget(key: 37, velocity: 90)?.key == 37)
    s.send([0xc0, 1])
    #expect(s.selection()?.resolution == .exact)
    #expect(s.noteTarget(key: 37, velocity: 90)?.preset.bank == 16128)
    try s.configure(.init(profile: .xg, mappings: [
        .init(map: .xg, kind: .sfxKit, program: 0, target: nil),
        .init(map: .xg, kind: .sfxKit, program: 1, target: gsSFX)
    ]))
    s.send(Wire.select(126, 0, 0))
    #expect(s.selection()?.resolution == .rule)
    #expect(s.noteTarget(key: 72, velocity: 90) == nil)
    s.send([0xc0, 1])
    #expect(s.selection()?.resolution == .rule)
    #expect(s.noteTarget(key: 37, velocity: 90) == nil)
    #expect(s.noteTarget(key: 53, velocity: 90)?.key == 53)
    let collision = try Synthesizer(soundFont: effectsBank([Wire.patch(126, 1, "User Bass")]))
    collision.send(Wire.xgOn + Wire.select(126, 0, 1))
    #expect(collision.selection()?.reason == .conflictingPreset)
    #expect(collision.noteTarget(key: 37, velocity: 90) == nil)
}

@Test func noteTargetAppliesVelocityLimitsAndRejectsInvalidInput() throws {
    let s = try Fixture.synth()
    for (k, v): (UInt8, UInt8) in [(128, 100), (64, 0), (64, 128), (.max, .max)] {
        #expect(s.noteTarget(key: k, velocity: v) == nil)
    }
    #expect(s.noteTarget(key: 64, velocity: 100, channel: 16) == nil)
    s.send(Wire.xgOn + Wire.xg([8, 0, 0x0c, 32]) + Wire.xg([8, 0, 0x0d, 66]))
    #expect(s.noteTarget(key: 60, velocity: 90)?.velocity == 49)
    s.send(Wire.xg([8, 0, 0x0f, 61]))
    #expect(s.noteTarget(key: 60, velocity: 90) == nil)
    #expect(s.noteTarget(key: 61, velocity: 90)?.key == 61)
}

@Test func noteTargetCInterfaceChecksBounds() throws {
    var raw = NeiroNoteTarget()
    #expect(neiro_synth_note_target(nil, 0, 60, 70, &raw) == 0)
    try Fixture.withFile(Fixture.sf2()) { url in
        let bank = try #require(neiro_bank_open(url.path, nil, 0))
        defer { neiro_bank_free(bank) }
        let s = try #require(neiro_synth_create(bank, 48000, 8))
        defer { neiro_synth_free(s) }
        #expect(neiro_synth_note_target(s, 0, 60, 70, nil) == 0)
        #expect(neiro_synth_note_target(s, 32, 60, 70, &raw) == 0)
        #expect(neiro_synth_note_target(s, 0, 128, 70, &raw) == 0)
        #expect(neiro_synth_note_target(s, 0, 60, .max, &raw) == 0)
        #expect(neiro_synth_note_target(s, 0, 60, 0, &raw) == 0)
        #expect(neiro_synth_note_target(s, 0, 60, 70, &raw) == 1)
        #expect(raw.bank == 0 && raw.preset == 0 && raw.key == 60 && raw.velocity == 70)
        #expect(neiro_synth_active_voices(s) == 0)
    }
}
