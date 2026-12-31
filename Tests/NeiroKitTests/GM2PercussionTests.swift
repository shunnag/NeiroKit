// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private let level2: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 3, 0xf7]
private let drumPrograms = [0, 8, 16, 24, 25, 32, 40, 48, 56]

private func drumSets(bank: Int = 128, short: Bool = false) throws -> SoundFont {
    let patches = [Fixture.piano] + drumPrograms.map { Wire.patch(bank, $0, "Kit \($0)") }
    if !short { return try Fixture.bank(Fixture.sf2(patches: patches)) }
    let attack = Fixture.Zone(generators: [
        (33, -32768), (34, -32768), (35, -32768), (38, -32768), (54, 0), (53, 0)
    ])
    return try Fixture.bank(Fixture.sf2(patches: patches, zones: [attack]))
}

@Test func gm2ReservesSilentKeysInAllNinePercussionSets() throws {
    for bank in [128, 120 << 7] {
        let s = try Synthesizer(soundFont: drumSets(bank: bank))
        s.send(level2)
        var played = 0, stray = 0
        for pc in drumPrograms {
            s.send(Wire.select(120, 0, UInt8(pc)))
            let range = pc == 56 ? 39...84 : 27...(pc == 48 ? 88 : 87)
            for n in 27...88 {
                let tone = s.noteTarget(key: UInt8(n), velocity: 100)
                if range.contains(n) {
                    if tone?.key == UInt8(n) && tone?.preset.bank == UInt16(bank) &&
                        tone?.preset.program == UInt16(pc) { played += 1 }
                } else {
                    if tone != nil { stray += 1 }
                    s.send([0x90, UInt8(n), 100])
                }
            }
        }
        #expect(played == 535)
        #expect(stray == 0)
        #expect(s.render(frames: 128).allSatisfy { $0 == 0 })
    }
}

@Test func gm2ChokesDependOnTheKitAndSurviveRestoring() throws {
    let s = try Synthesizer(soundFont: drumSets(), configuration: .init(profile: .gm2))
    func check(_ pc: UInt8, _ first: UInt8, _ second: UInt8, _ choke: Bool) throws {
        s.reset()
        s.send([0xc9, pc])
        let state = try s.snapshot()
        s.reset()
        try s.restore(state)
        s.send([0x99, first, 111])
        _ = s.render(frames: 64)
        #expect(s.activeVoices == 1)
        s.send([0x99, second, 105])
        _ = s.render(frames: 512)
        #expect(s.activeVoices == (choke ? 1 : 2), "kit \(pc), \(first) then \(second)")
    }
    for pc in drumPrograms.map(UInt8.init) {
        if pc != 56 {
            for first: UInt8 in [71, 73, 78, 80, 86] { try check(pc, first + 1, first, true) }
            try check(pc, 30, 29, pc != 48)
            try check(pc, 29, 27, pc == 48)
        }
        try check(pc, 46, 42, pc != 48 && pc != 56)
        try check(pc, 42, 41, pc == 56)
        try check(pc, 80, 81, pc != 56)
        try check(pc, 44, 46, pc != 48 && pc != 56)
        try check(pc, 72, 73, false)
    }
}

@Test func gm2NaturalDrumTailsAndGatedEffects() throws {
    let s = try Synthesizer(soundFont: drumSets(short: true), configuration: .init(profile: .gm2))
    for pc in drumPrograms.map(UInt8.init) {
        let range: ClosedRange<UInt8> = pc == 56 ? 39...84 : 27...(pc == 48 ? 88 : 87)
        s.send([0xc9, pc, 0xb9, 91, 0])
        var tails = [UInt8]()
        for key in range {
            s.send([0x99, key, 120])
            _ = s.render(frames: 4)
            #expect(s.activeVoices == 1)
            s.send([0x89, key, 0])
            _ = s.render(frames: 10)
            if s.activeVoices != 0 { tails.append(key) }
            _ = s.render(frames: 2400)
            #expect(s.activeVoices == 0)
        }
        let expected = range.filter { !(pc == 48 && $0 == 88 || pc == 56 && $0 >= 47) }
        #expect(tails == expected)
    }
}

@Test func gm2LayerWithLoopsStillHasAnEndpoint() throws {
    let s = try Synthesizer(soundFont: drumSets(), configuration: .init(profile: .gm2))
    s.send([0x99, 71, 105])
    _ = s.render(frames: 3072)
    #expect(s.activeVoices == 1)
    s.send([0x99, 71, 0])
    _ = s.render(frames: 2048)
    #expect(s.activeVoices == 0)
}

@Test func gm2ExplicitAndDirectKitsKeepCustomKeys() throws {
    let sf = try drumSets()
    let address = SoundFontAddress(bank: 128, program: 56)
    let conf = MIDIConfiguration(profile: .gm2, mappings: [
        .init(map: .gm2, kind: .drum, program: 56, target: address)
    ])
    let s = try Synthesizer(soundFont: sf, configuration: conf)
    s.send(Wire.select(120, 0, 56))
    #expect(s.selection()?.resolution == .rule)
    #expect(s.noteTarget(key: 35, velocity: 120)?.preset == address)
    let plain = try Synthesizer(soundFont: sf, configuration: .init(profile: .gm2))
    #expect(plain.select(bank: 128, program: 56))
    #expect(plain.noteTarget(key: 35, velocity: 120)?.preset == address)
    let saved = try plain.snapshot()
    plain.send(Wire.select(120, 0, 56))
    #expect(plain.noteTarget(key: 35, velocity: 120) == nil)
    try plain.restore(saved)
    #expect(plain.noteTarget(key: 35, velocity: 120)?.preset == address)
}

@Test func gm2MissingEffectsDoNotPlayUnrelatedDrumKeys() throws {
    let sf = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(0, 120, "Fret"), Wire.patch(0, 122, "Shore"),
        Wire.patch(1, 122, "Rain"), Wire.patch(2, 122, "Unrelated"),
        Wire.patch(15491, 122, "Packed wind"), Wire.patch(8192, 35, "Stream"),
        Wire.patch(0, 126, "Applause")
    ]))
    let s = try Synthesizer(soundFont: sf)
    s.send(level2 + Wire.select(120, 0, 56))
    #expect(s.selection()?.resolution == .fallback)
    for n in UInt8(39)...46 {
        let t = try #require(s.noteTarget(key: n, velocity: 106))
        #expect(t.preset == SoundFontAddress(bank: 128, program: 0))
        #expect(t.velocity == 106 && t.key == n - 12)
    }
    for k: UInt8 in [26, 27, 35, 38, 48, 65, 80, 84, 85, 88, 122] {
        #expect(s.noteTarget(key: k, velocity: 105) == nil)
    }
    let targets: [(UInt8, UInt16, UInt16)] = [
        (47, 0, 120), (58, 0, 126), (79, 1, 122), (81, 15491, 122), (82, 0, 122), (83, 8192, 35)
    ]
    for (key, bank, pc) in targets {
        let tone = try #require(s.noteTarget(key: key, velocity: 105))
        #expect(tone.preset == SoundFontAddress(bank: bank, program: pc))
        #expect(tone.key == 69 && tone.velocity == 105)
    }
    s.send([0xb0, 0, 121, 32, 1])
    let saved = try s.snapshot()
    s.send([0xc0, 122])
    #expect(s.selection()?.kind == .melodic)
    try s.restore(saved)
    #expect(s.noteTarget(key: 79, velocity: 100)?.preset == SoundFontAddress(bank: 1, program: 122))
    #expect(s.noteTarget(key: 35, velocity: 100) == nil)
}

@Test func gm2EffectsScanRecordsActualPresetForLiveInput() throws {
    let sf = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(15489, 122, "Rain", high: true),
        Wire.patch(1, 122, "Rain"), Wire.patch(8192, 32, "Rain")
    ]))
    let events: [[UInt8]] = [level2, [0xb0, 0, 120], [0xb0, 32, 0], [0xc0, 56], [0x90, 79, 117]]
    let song = try MIDIFile(events: events.map { .init(time: 0, bytes: $0) }, duration: 0.1)
    let wanted = SoundFontAddress(bank: 15489, program: 122)
    let used = try sf.requiredPresets(for: song)
    #expect(used.contains(wanted))
    #expect(!used.contains(SoundFontAddress(bank: 1, program: 122)))
    let ready = try sf.preparing(for: song)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
    let serial = try Synthesizer(soundFont: sf)
    for event in events {
        serial.send(event)
        if event == level2 { #expect(live.sendSystemExclusive(event)) }
        else { #expect(live.sendChannelMessages(event)) }
    }
    #expect(serial.noteTarget(key: 79, velocity: 117)?.preset == wanted)
    var samples = [Float](repeating: 0, count: 1024)
    samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
    #expect(samples.contains { $0 != 0 })
    #expect(serial.render(frames: 512) == samples)
    #expect(live.overruns == 0)
}

private func flatKit(_ program: Int, _ name: String, keys: [Int] = Array(13...84)) -> Fixture.Patch {
    .init(name: name, bank: 128, program: program, zones: keys.map {
        Fixture.Zone(generators: [(43, $0 * 257), (41, 0)])
    })
}

private func flatDrums() throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 47, "Timpani"), Wire.patch(0, 126, "Applause"),
        flatKit(0, "Standard Kit 1"), flatKit(8, "Room Kit"), flatKit(16, "Rock Kit"),
        flatKit(24, "Electro Kit"), flatKit(25, "Analog Kit"), flatKit(32, "Jazz Kit"),
        flatKit(40, "Brush Kit"), flatKit(48, "Classic Kit")
    ]))
}

@Test func gm2RoutesAnIdentifiedXGKitWithoutChangingDirectPlayback() throws {
    let bank = try flatDrums()
    let s = try Synthesizer(soundFont: bank)
    s.send(level2)
    func check(_ key: UInt8, _ targetKey: UInt8, _ pc: UInt16, _ b: UInt16 = 128) throws {
        let t = try #require(s.noteTarget(key: key, velocity: 112))
        #expect(t.preset == SoundFontAddress(bank: b, program: pc))
        #expect(t.key == targetKey)
    }
    for program in drumPrograms.dropLast() {
        let pc = UInt16(program)
        s.send(Wire.select(120, 0, UInt8(program)))
        let electronic = pc == 24 || pc == 25
        for key in UInt8(27)...34 where pc != 48 || key >= 31 {
            try check(key, key == 31 ? 32 : key - 12, pc)
        }
        try check(85, 30, electronic ? 0 : pc)
        try check(86, 13, pc)
        try check(87, 14, pc)
        try check(78, 78, electronic ? 0 : pc)
        try check(79, 79, electronic ? 0 : pc)
        if pc != 48 {
            try check(38, pc == 40 ? 40 : 38, pc)
            try check(39, pc == 40 ? 38 : 39, pc)
            try check(40, pc == 40 ? 26 : 40, pc)
            #expect(s.noteTarget(key: 88, velocity: 100) == nil)
        }
    }
    try check(27, 42, 48)
    try check(28, 44, 48)
    try check(29, 46, 48)
    try check(30, 51, 48)
    try check(39, 30, 48)
    for key in UInt8(41)...53 { try check(key, key, 47, 0) }
    try check(88, 69, 126, 0)
    s.send(Wire.select(120, 0, 56))
    for key in UInt8(39)...46 { try check(key, key == 43 ? 32 : key - 24, 0) }
    #expect(s.select(bank: 128, program: 0))
    try check(27, 27, 0)
    #expect(s.noteTarget(key: 86, velocity: 120) == nil)
}

@Test func gm2LeavesAmbiguousKitsAndExtensionsAlone() throws {
    let standard = flatKit(0, "Standard Kit")
    let other = flatKit(8, "Room Kit")
    let banks: [[Fixture.Patch]] = [
        [Wire.patch(128, 0, "Standard Kit")],
        [flatKit(0, "Standard Kit", keys: Array(14...84))],
        [flatKit(0, "Standard Kit", keys: Array(13...85))],
        [flatKit(0, "Custom"), other],
        [standard, flatKit(8, "Room Kit 2")],
        [standard, flatKit(8, "Room Kit", keys: Array(13...84).filter { $0 != 73 })],
        [standard, flatKit(11, "Rock Kit")],
        [standard, Wire.patch(15360, 0, "Standard Kit")]
    ]
    for patches in banks {
        let s = try Fixture.synth(Fixture.sf2(patches: [Fixture.piano] + patches))
        s.send(level2 + Wire.select(120, 0, UInt8(patches.last!.program)))
        #expect(s.noteTarget(key: 27, velocity: 100)?.key == 27)
    }
    let s = try Synthesizer(soundFont: flatDrums(), configuration: .init(profile: .gm2, mappings: [
        .init(map: .gm2, kind: .drum, program: 8, target: .init(bank: 128, program: 8))
    ]))
    s.send(Wire.select(120, 0, 8))
    #expect(s.noteTarget(key: 27, velocity: 100)?.key == 27)
}

@Test func gm2RestoresAndPreparesTheActualPercussionSources() throws {
    let font = try flatDrums()
    let bytes: [[UInt8]] = [level2, [0xb0, 0, 120], [0xb0, 32, 0], [0xc0, 48],
                           [0x90, 44, 106], [0x90, 88, 117], [0xc0, 24], [0x90, 85, 111]]
    let file = try MIDIFile(events: bytes.map { .init(time: 0, bytes: $0) }, duration: 0.2)
    let used = try font.requiredPresets(for: file)
    #expect(used.contains(SoundFontAddress(bank: 0, program: 47)))
    #expect(used.contains(SoundFontAddress(bank: 0, program: 126)))
    #expect(used.contains(SoundFontAddress(bank: 128, program: 0)))
    let a = try Synthesizer(soundFont: font)
    let b = try Synthesizer(soundFont: font.preparing(for: file))
    for message in bytes {
        a.send(message)
        b.send(message)
    }
    let audio = a.render(frames: 480)
    #expect(audio.contains { $0 != 0 })
    #expect(audio == b.render(frames: 480))
    let state = try a.snapshot()
    b.reset()
    try b.restore(state)
    #expect(b.noteTarget(key: 85, velocity: 98)?.preset == SoundFontAddress(bank: 128, program: 0))
    // Stripping Standard leaves the layout of a retained Rock Kit intact.
    let part = try font.preparing([.init(bank: 128, program: 16)])
    let c = try Synthesizer(soundFont: part)
    c.send(level2 + Wire.select(120, 0, 16))
    #expect(c.noteTarget(key: 86, velocity: 100)?.key == 13)
}

@Test func gm2SubstitutesOrchestralVoicesWithoutStealingOtherParts() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(0, 47, "Timpani"), Wire.patch(15488, 126, "Applause")
    ]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .gm2))
    s.send(Wire.select(120, 0, 48))
    #expect(s.noteTarget(key: 27, velocity: 100)?.key == 42)
    #expect(s.noteTarget(key: 27, velocity: 100, channel: 9)?.key == 27)
    #expect(s.noteTarget(key: 39, velocity: 100)?.key == 85)
    #expect(s.noteTarget(key: 88, velocity: 100)?.preset == SoundFontAddress(bank: 15488, program: 126))
    s.send([0x99, 46, 100, 0x90, 27, 106, 44, 96, 46, 113])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 4)
}

@Test func gm2EffectKitIgnoresIndependentMelodicAndXGRules() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(1, 122, "Rain"), Wire.patch(8192, 32, "Rain")
    ]))
    let conf = MIDIConfiguration(profile: .gm2, mappings: [
        .init(map: .gm2, variation: 1, program: 122, target: nil),
        .init(map: .xg, kind: .sfx, program: 32, target: .init(bank: 0, program: 0))
    ])
    let s = try Synthesizer(soundFont: bank, configuration: conf)
    s.send(Wire.select(120, 0, 56))
    #expect(s.noteTarget(key: 79, velocity: 100)?.preset == SoundFontAddress(bank: 1, program: 122))
    s.send(Wire.select(121, 1, 122))
    #expect(s.selection()?.target == nil)
}
