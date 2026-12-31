// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

// Use the generated fixture waveform for all keys. Programs are zero-based.
private let firstSet = [36, 37, 39, 52] + Array(68...73) + [84, 85, 86, 90, 91]
private let secondSet = Array(36...42) + Array(52...62) + Array(68...72) + Array(84...87)

private func separated(_ pc: Int, _ name: String, _ keys: [Int], extra: [Fixture.Zone] = []) -> Fixture.Patch {
    let zones = keys.map { Fixture.Zone(generators: [(43, $0 * 257), (41, 0)]) }
    return Fixture.Patch(name: name, bank: 128, program: pc, zones: zones + extra)
}

private func percussionBank(_ kits: [Fixture.Patch]) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [Fixture.piano] + kits))
}

private let flatOne = separated(98, "Sound Effects 1", firstSet)
private let flatTwo = separated(99, "Sound Effects 2", secondSet)
private let gmEffects = separated(56, "Sound Effects", Array(39...84))
private let standard2 = separated(1, "Standard Kit 2", Array(13...84))
private let gsStandard = separated(0, "Standard Kit 1", Array(27...87))

@Test func flatPercussionIdentifiesXGEffectSlots() throws {
    let s = try Synthesizer(soundFont: percussionBank([flatOne, flatTwo]), configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 1))
    #expect(s.selection()?.resolution == .alias)
    #expect(s.noteTarget(key: 37, velocity: 100)?.key == 37)
    s.send([0xc0, 0])
    #expect(s.noteTarget(key: 72, velocity: 100)?.preset == .init(bank: 128, program: 98))
}

@Test func flatPercussionRecognizesFullGM2Effects() throws {
    let s = try Synthesizer(soundFont: percussionBank([gmEffects]), configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 1))
    #expect(s.selection()?.resolution == .fallback)
    #expect(s.noteTarget(key: 37, velocity: 100)?.key == 59)
}

@Test func flatPercussionUsesStandardXGForSakura() throws {
    let standard = separated(0, "Standard Kit 1", Array(13...84))
    let s = try Synthesizer(soundFont: percussionBank([standard]), configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 32))
    #expect(s.selection()?.resolution == .fallback)
    #expect(s.noteTarget(key: 44, velocity: 100)?.key == 41)
    #expect(s.noteTarget(key: 76, velocity: 100) == nil)
}

@Test func flatPercussionFindsLowKeysInSecondStandardKit() throws {
    let s = try Synthesizer(soundFont: percussionBank([gsStandard, standard2]), configuration: .init(profile: .xg))
    s.send(Wire.select(127, 0, 0))
    for k: UInt8 in [19, 23, 24] {
        let t = s.noteTarget(key: k, velocity: 100)
        #expect(t?.preset == .init(bank: 128, program: 1))
        #expect(t?.key == k)
    }
}

@Test func flatPercussionRequiresAddressesNamesAndEveryDiscreteKey() throws {
    let wide = Fixture.Zone(generators: [(43, 36 + 256 * 91), (41, 0)])
    let tests = [
        separated(98, "Custom", firstSet),
        separated(98, "Sound Effects 2", firstSet),
        separated(99, "Sound Effects 2", firstSet),
        separated(98, "Sound Effects 1", firstSet + [40]),
        separated(98, "Sound Effects 1", firstSet.filter { $0 != 73 }),
        separated(99, "Sound Effects 2", Array(secondSet.dropLast())),
        separated(99, "Sound Effects 2", secondSet, extra: [wide]),
        separated(56, "Sound Effects", Array(39...83)),
        separated(56, "Sound Effects", Array(38...84)),
        separated(56, "Sound Effects", Array(39...84), extra: [wide])
    ]
    for patch in tests {
        let s = try Synthesizer(soundFont: percussionBank([patch]), configuration: .init(profile: .xg))
        for pc: UInt8 in 0...1 {
            s.send(Wire.select(126, 0, pc))
            #expect(s.selection()?.resolution == .silent)
            #expect(s.noteTarget(key: 37, velocity: 96) == nil)
        }
    }
}

@Test func flatPercussionRespectsNativeKitsExplicitRulesAndGSSelections() throws {
    let whole = try percussionBank([flatOne, flatTwo, gmEffects, Wire.patch(16128, 0, "Packed"),
                                    Wire.patch(126, 1, "XG SFX 2")])
    let s = try Synthesizer(soundFont: whole, configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 0))
    #expect(s.selection()?.target == .init(bank: 16128, program: 0))
    s.send([0xc0, 1])
    #expect(s.selection()?.target == .init(bank: 126, program: 1))
    let bank = try percussionBank([flatOne, flatTwo, gmEffects])
    let t = try Synthesizer(soundFont: bank)
    let target = SoundFontAddress(bank: 128, program: 56)
    try t.configure(.init(profile: .xg, mappings: [
        .init(map: .xg, kind: .sfxKit, program: 0, target: nil),
        .init(map: .xg, kind: .sfxKit, program: 1, target: target)
    ]))
    t.send(Wire.select(126, 0, 0))
    #expect(t.selection()?.resolution == .rule)
    #expect(t.noteTarget(key: 72, velocity: 100) == nil)
    t.send([0xc0, 1])
    #expect(t.selection()?.resolution == .rule)
    #expect(t.noteTarget(key: 37, velocity: 96) == nil)
    #expect(t.noteTarget(key: 54, velocity: 96)?.key == 54)
    for profile in [MIDIProfile.gm2, .sc55, .sc88Pro] {
        try t.configure(.init(profile: profile))
        t.send(Wire.select(profile == .gm2 ? 120 : 0, 0, 56, channel: 9))
        #expect(t.selection(channel: 9)?.target == target)
        #expect(t.noteTarget(key: 59, velocity: 88, channel: 9)?.key == 59)
        #expect(t.noteTarget(key: 37, velocity: 88, channel: 9) == nil)
    }
    let conflict = try Synthesizer(soundFont: percussionBank([flatOne, Wire.patch(126, 0, "Bass")]))
    conflict.send(Wire.xgOn + Wire.select(126, 0, 0))
    #expect(conflict.selection()?.reason == .conflictingPreset)
}

@Test func flatPercussionUsesOnlyTheKeysInTheRequestedEffectMap() throws {
    let bank = try percussionBank([flatOne, flatTwo])
    for font in [bank, try bank.preparing([.init(bank: 128, program: 98), .init(bank: 128, program: 99)])] {
        let s = try Synthesizer(soundFont: font)
        for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
            try s.configure(.init(profile: profile))
            for pc: UInt8 in 0...1 {
                s.send(Wire.select(126, 0, pc))
                let target = SoundFontAddress(bank: 128, program: UInt16(98 + pc))
                #expect(s.selection()?.target == target)
                let keys = pc == 0 ? firstSet : secondSet
                for n: UInt8 in 0...127 {
                    let r = s.noteTarget(key: n, velocity: 109)
                    if keys.contains(Int(n)) && (n != 90 || profile == .xg) {
                        #expect(r?.preset == target)
                        #expect(r?.key == n)
                        #expect(r?.velocity == 109)
                    } else {
                        #expect(r == nil)
                    }
                }
            }
        }
        #expect(s.select(bank: 128, program: 98))
        #expect(s.noteTarget(key: 90, velocity: 109)?.key == 90)
    }
}

@Test func flatPercussionPreservesVelocityGapsAndFallsBackOnlyForMissingKeys() throws {
    let loud = Fixture.Zone(generators: [(43, 37 * 257), (44, 80 + 127 * 256), (41, 0)])
    let kit = separated(99, "Sound Effects 2", secondSet.filter { $0 != 37 }, extra: [loud])
    let bank = try percussionBank([kit, gmEffects, Wire.patch(8192, 91, "Burst")])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 1))
    #expect(s.noteTarget(key: 37, velocity: 79) == nil)
    #expect(s.noteTarget(key: 37, velocity: 80)?.key == 37)
    #expect(s.noteTarget(key: 60, velocity: 100)?.preset == .init(bank: 128, program: 99))
    #expect(s.noteTarget(key: 73, velocity: 100)?.key == 58)
    #expect(s.noteTarget(key: 73, velocity: 100)?.preset == .init(bank: 128, program: 56))
    #expect(s.noteTarget(key: 63, velocity: 100)?.preset == .init(bank: 8192, program: 91))
    try s.configure(.init(profile: .xgLite))
    s.send(Wire.select(126, 0, 1))
    #expect(s.noteTarget(key: 73, velocity: 100) == nil)
    #expect(s.noteTarget(key: 63, velocity: 100) == nil)
}

@Test func flatPercussionScansAlternatesAndRestoresWithOnlyUsedPresets() throws {
    let bank = try percussionBank([flatTwo, gsStandard, standard2, gmEffects, Wire.patch(8192, 91, "Burst")])
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.xgOn),
        .init(time: 0, bytes: [0xb9, 0, 127]),
        .init(time: 0, bytes: [0xc9, 0]),
        .init(time: 0, bytes: [0x99, 19, 100]),
        .init(time: 0, bytes: [0xb9, 0, 126]),
        .init(time: 0, bytes: [0xc9, 1]),
        .init(time: 0, bytes: [0x99, 37, 100]),
        .init(time: 0, bytes: [0x99, 73, 90]),
        .init(time: 0, bytes: [0x99, 63, 100])
    ], duration: 0.1)
    let needed = try bank.requiredPresets(for: file)
    for pc: UInt16 in [1, 56, 99] { #expect(needed.contains(.init(bank: 128, program: pc))) }
    #expect(needed.contains(.init(bank: 8192, program: 91)))
    for font in [bank, try bank.preparing(for: file)] {
        let s = try Synthesizer(soundFont: font)
        s.send(Wire.xgOn + Wire.select(126, 0, 1, channel: 9))
        let saved = try s.snapshot()
        s.send(Wire.gm)
        try s.restore(saved)
        #expect(s.noteTarget(key: 37, velocity: 100, channel: 9)?.key == 37)
        #expect(s.noteTarget(key: 73, velocity: 100, channel: 9)?.key == 58)
        #expect(s.noteTarget(key: 63, velocity: 100, channel: 9)?.preset.bank == 8192)
        s.send([0x99, 37, 100])
        #expect(s.render(frames: 256).contains { $0 != 0 })
        s.send(Wire.select(127, 0, 0, channel: 9))
        #expect(s.noteTarget(key: 24, velocity: 100, channel: 9)?.preset.program == 1)
    }
}

@Test func flatPercussionRejectsPartialStandardKitsAndKeepsDedicatedSources() throws {
    for bad in [separated(1, "Standard Kit 2", Array(13...83)),
                separated(1, "Standard Kit 2", Array(13...85)),
                separated(1, "Custom", Array(13...84))] {
        let s = try Synthesizer(soundFont: percussionBank([gsStandard, bad]), configuration: .init(profile: .xg))
        s.send(Wire.select(127, 0, 0))
        #expect(s.noteTarget(key: 19, velocity: 92) == nil)
        #expect(s.noteTarget(key: 23, velocity: 92) == nil)
    }
    let p = try percussionBank([gsStandard, standard2, Wire.patch(24, 115, "Finger Snaps"),
                                 Wire.patch(11, 124, "MC-500 Beep")])
    let s = try Synthesizer(soundFont: p, configuration: .init(profile: .xg))
    s.send(Wire.select(127, 0, 0))
    #expect(s.noteTarget(key: 19, velocity: 90)?.preset.bank == 24)
    #expect(s.noteTarget(key: 23, velocity: 90)?.preset.bank == 11)
}

@Test func flatPercussionRecognizesTheShorterFirstKitAndPreservesGaps() throws {
    let lite = separated(98, "Sound Effects 1", firstSet.filter { $0 != 90 })
    let bank = try percussionBank([lite, Wire.patch(8192, 54, "Effect")])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(126, 0, 0))
    #expect(s.selection()?.resolution == .alias)
    #expect(s.noteTarget(key: 90, velocity: 80)?.preset == .init(bank: 8192, program: 54))
    #expect(s.noteTarget(key: 91, velocity: 80)?.preset == .init(bank: 128, program: 98))
    try s.configure(.init(profile: .xgLiteExtended))
    s.send(Wire.select(126, 0, 0))
    #expect(s.noteTarget(key: 90, velocity: 80) == nil)
    #expect(s.noteTarget(key: 91, velocity: 80)?.preset == .init(bank: 128, program: 98))
}
