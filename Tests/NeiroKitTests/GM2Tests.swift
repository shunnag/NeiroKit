// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let gm2On: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 3, 0xf7]
private let gm2Off: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 2, 0xf7]
private let instruments = 121 << 7
private let kits = 120 << 7

private func gm2Bank() throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(0, 4, "Basic"),
        Wire.patch(1, 0, "Other map", high: true), Wire.patch(121, 4, "Other bank"),
        Wire.patch(instruments + 1, 0, "Variation", high: true),
        Wire.patch(instruments + 3, 4, "Variation 3", high: true),
        Wire.patch(128, 8, "Room"), Wire.patch(kits, 8, "Packed Room", high: true),
        Wire.patch(128, 16, "Power", high: true)
    ]))
}

@Test func gm2SystemOnUsesAddressAndDeviceDefaults() throws {
    let s = try Synthesizer(soundFont: gm2Bank(), configuration: .init(profile: .sc88, deviceNumber: 6))
    s.send([0x90, 60, 100])
    s.send([0xf0, 0x7e, 0x15, 9, 3, 0xf7])
    s.send([0xf0, 0x7e, 0x16, 9, 3, 1, 0xf7])
    #expect(s.selection()?.map == .sc88)
    #expect(s.activeVoices == 1)
    s.send([0xf0, 0x7e, 0x16, 9, 0xf8])
    s.send([3, 0xf7])
    #expect(s.activeVoices == 0)
    #expect(s.configuration.profile == .sc88)
    for port in MIDIPort.allCases {
        for ch in UInt8(0)..<16 {
            let v = try #require(s.selection(channel: ch, port: port))
            #expect(v.map == .gm2)
            #expect(v.kind == (ch == 9 ? .drum : .melodic))
            #expect(v.msb == (ch == 9 ? 120 : 121))
            #expect(v.lsb == 0 && v.program == 0)
        }
    }
    s.send(gm2Off)
    #expect(s.selection()?.map == .sc88)
    s.send(gm2On + Wire.gm)
    #expect(s.selection()?.map == .gm)
    s.send(gm2On + Wire.gs([0x40, 0, 0x7f, 0], id: 0x16))
    #expect(s.selection()?.map == .sc88)
    s.send(gm2On + Wire.xg([0, 0, 0x7e, 0], id: 0x16))
    #expect(s.selection()?.map == .xg)
    s.send(gm2On)
    #expect(s.selection()?.map == .gm2)
    s.reset()
    #expect(s.selection()?.map == .sc88)
}

@Test func gm2PackedVoicesAndCapitalToneFallback() throws {
    let s = try Synthesizer(soundFont: gm2Bank(), configuration: .init(profile: .gm2))
    s.send([0xb0, 32, 1])
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 0))
    s.send([0xc0, 0])
    #expect(s.selection()?.target == SoundFontAddress(bank: 15489, program: 0))
    #expect(s.selection()?.resolution == .exact)
    s.send(Wire.select(121, 3, 4))
    #expect(s.selection()?.target == SoundFontAddress(bank: 15491, program: 4))
    s.send(Wire.select(121, 1, 4))
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 4))
    #expect(s.selection()?.resolution == .fallback)
    #expect(s.selection()?.reason == .missingPreset)
    s.send([0xb0, 32, 0, 121, 0, 0xc0, 4])
    #expect(s.selection()?.resolution == .exact)
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 4))
    #expect(s.select(bank: 15489, program: 0))
    s.send([0xc0, 0])
    #expect(s.selection()?.target == SoundFontAddress(bank: 15489, program: 0))
    s.send(gm2Off)
    #expect(s.selection()?.map == .automatic)
    s.send(Wire.select(0, 1, 0))
    #expect(s.selection()?.map == .sc55Map)
}

@Test func gm2DoesNotBorrowGSMapsOrFlatVariations() throws {
    var patches = (0..<128).map { Wire.patch(0, $0, "Base \($0)") }
    patches += [Fixture.drum, Wire.patch(1, 0, "Not GM2", high: true), Wire.patch(121, 1, "Not a variation")]
    let s = try Fixture.synth(Fixture.sf2(patches: patches))
    s.send(gm2On)
    for lsb in UInt8(0)...9 {
        for pc in UInt8(0)...127 {
            s.send(Wire.select(121, lsb, pc))
            let v = try #require(s.selection())
            #expect(v.map == .gm2 && v.kind == .melodic)
            #expect(v.target == SoundFontAddress(bank: 0, program: UInt16(pc)))
            #expect(v.resolution == (lsb == 0 ? .exact : .fallback))
        }
    }
}

@Test func gm2DrumsFollowProgramChangeAndRemainPerPart() throws {
    let s = try Synthesizer(soundFont: gm2Bank())
    s.send(gm2On)
    s.send([0xba, 0, 120, 32, 0])
    #expect(s.selection(channel: 10)?.kind == .melodic)
    s.send([0xca, 8])
    let room = try #require(s.selection(channel: 10))
    #expect(room.kind == .drum)
    #expect(room.target == SoundFontAddress(bank: 15360, program: 8))
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 128, program: 0))
    s.send([0xc9, 16])
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 128, program: 16))
    #expect(s.selection(channel: 10) == room)
    s.send([0xc9, 48])
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 128, program: 0))
    #expect(s.selection(channel: 9)?.resolution == .fallback)
    #expect(s.selection(channel: 10) == room)
    s.send(Wire.select(121, 1, 0, channel: 9))
    #expect(s.selection(channel: 9)?.kind == .melodic)
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 15489, program: 0))
    #expect(s.selection(channel: 10) == room)
    #expect(s.selection(channel: 10, port: .b)?.kind == .melodic)
    let saved = try s.snapshot()
    let other = try Synthesizer(soundFont: s.soundFont)
    try other.restore(saved)
    #expect(try other.snapshot() == saved)
    #expect(other.selection(channel: 10) == room)
    for synth in [s, other] { synth.send([0x9a, 38, 110, 0x99, 64, 105]) }
    let pcm = s.render(frames: 512)
    #expect(pcm.contains { $0 != 0 })
    #expect(other.render(frames: 512) == pcm)
}

@Test func gm2DrumsIgnoreFullMelodicMirrorsEvenAfterPreparation() throws {
    var patches = [Fixture.drum]
    for bank in [0, kits] {
        for pc in 0..<128 { patches.append(Wire.patch(bank, pc, "Voice \(pc)", high: true)) }
    }
    let bank = try Fixture.bank(Fixture.sf2(patches: patches))
    let kit = SoundFontAddress(bank: 128, program: 0)
    let ready = try bank.preparing([.init(bank: 15360, program: 0), kit])
    for f in [bank, ready] {
        let s = try Synthesizer(soundFont: f)
        s.send(gm2On + [0xc9, 0])
        #expect(s.selection(channel: 9)?.target == kit)
        #expect(s.noteTarget(key: 38, velocity: 100, channel: 9)?.preset == kit)
    }
}

@Test func gm2MissingCapitalToneStaysSilentAndDoesNotReuseTheLastVoice() throws {
    let s = try Synthesizer(soundFont: gm2Bank())
    s.send(gm2On + Wire.select(121, 1, 0))
    #expect(s.selection()?.target?.bank == 15489)
    s.send(Wire.select(121, 2, 73))
    #expect(s.selection()?.resolution == .silent)
    #expect(s.selection()?.reason == .missingPreset)
    #expect(s.noteTarget(key: 64, velocity: 110) == nil)
    s.send([0x90, 64, 110])
    #expect(s.render(frames: 512).allSatisfy { $0 == 0 })
    s.send([0xc0, 4])
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 4))
}

@Test func gm2DoesNotConfuseAPartialPackedKitWithAMelodicMirror() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(15360, 0, Fixture.piano.name, high: true)
    ]))
    s.send(gm2On)
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 15360, program: 0))
    s.send(Wire.select(120, 0, 8))
    #expect(s.selection()?.target == SoundFontAddress(bank: 15360, program: 0))
    #expect(s.selection()?.resolution == .fallback)
}

@Test func gm2MappingsPrecedePackedAndFallbackPrograms() throws {
    let conf = MIDIConfiguration(profile: .gm2, mappings: [
        .init(map: .gm2, kind: .melodic, variation: 1, program: 0, target: .init(bank: 1, program: 0)),
        .init(map: .gm2, kind: .melodic, variation: 0, program: 4, target: .init(bank: 0, program: 1)),
        .init(map: .gm2, kind: .melodic, variation: 2, program: 4, target: nil),
        .init(map: .gm2, kind: .drum, program: 0, target: .init(bank: 128, program: 16))
    ])
    let copy = try JSONDecoder().decode(MIDIConfiguration.self, from: JSONEncoder().encode(conf))
    #expect(conf == copy)
    let s = try Synthesizer(soundFont: gm2Bank(), configuration: copy)
    s.send(Wire.select(121, 1, 0))
    #expect(s.selection()?.resolution == .rule)
    #expect(s.selection()?.target == SoundFontAddress(bank: 1, program: 0))
    s.send(Wire.select(121, 1, 4))
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 1))
    s.send(Wire.select(121, 2, 4))
    #expect(s.selection()?.target == nil)
    #expect(s.noteTarget(key: 60, velocity: 90) == nil)
    s.send(Wire.select(120, 0, 48))
    #expect(s.selection()?.target == SoundFontAddress(bank: 128, program: 16))
}

@Test func gm2SystemOnAndOffAreIndependentOnBothGSMode2Ports() throws {
    for port in MIDIPort.allCases {
        let other: MIDIPort = port == .a ? .b : .a
        let s = try Synthesizer(soundFont: gm2Bank())
        s.send(Wire.gs([0, 0, 127, 1]))
        s.send(gm2On + Wire.select(121, 1, 0), port: port)
        #expect(s.selection(port: port)?.map == .gm2)
        #expect(s.selection(port: other)?.map == .sc88Pro)
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        #expect(s.selection(port: port)?.target == SoundFontAddress(bank: 15489, program: 0))
        s.send(gm2Off, port: port)
        #expect(s.selection(port: port)?.map == .sc88Pro)
        #expect(s.selection(port: other)?.map == .sc88Pro)
    }
}

@Test func gm2LiveAndFileUseTheSamePackedPresetAndFallback() throws {
    let font = try gm2Bank()
    for lsb in UInt8(1)...3 {
        let changes: [[UInt8]] = [[0xb0, 0, 121], [0xb0, 32, lsb], [0xc0, 0], [0x90, 60, 100]]
        let events = ([gm2On] + changes).map { MIDIFile.Event(time: 0, bytes: $0) }
        let file = try MIDIFile(events: events, duration: 0.1)
        let target = SoundFontAddress(bank: lsb == 1 ? 15489 : 0, program: 0)
        #expect(try font.requiredPresets(for: file).contains(target))
        let ready = try font.preparing(for: file)
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
        #expect(live.sendSystemExclusive(gm2On))
        let serial = try Synthesizer(soundFont: font)
        serial.send(gm2On)
        for change in changes {
            serial.send(change)
            #expect(live.sendChannelMessages(change))
        }
        #expect(serial.selection()?.target == target)
        var samples = [Float](repeating: 0, count: 1024)
        samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(samples.contains { $0 != 0 })
        #expect(samples == serial.render(frames: 512))
        #expect(live.overruns == 0)
    }
}

@Test func gm2OnlyUsesMatchingFlatVoicesAndEffects() throws {
    let regular = [14, 24, 25, 38, 80, 120, 122, 123, 124, 127]
    let base = regular.map { Wire.patch(0, $0, "Base \($0)") }
    let patches = [
        Wire.patch(8, 14, "Bells"),
        Wire.patch(8, 24, "Ukulele", high: true),
        Wire.patch(8, 25, "12-String Guitar", high: true),
        Wire.patch(16, 25, "Mandolin", high: true),
        Wire.patch(8, 38, "Synth Bass 3", high: true),
        Wire.patch(8, 80, "Sine Wave", high: true),
        Wire.patch(1, 120, "Gtr. Cut Noise"),
        Wire.patch(1, 122, "Rain", high: true),
        Wire.patch(2, 122, "Thunder (custom)"),
        Wire.patch(4, 123, "Kitty"),
        Wire.patch(7, 124, "Scratch 2"),
        Wire.patch(3, 127, "Explosion", high: true)
    ]
    let font = try Fixture.bank(Fixture.sf2(patches: base + patches))
    let s = try Synthesizer(soundFont: font)
    s.send(gm2On)
    let shared: [(UInt8, UInt8, UInt16)] = [
        (24, 1, 8), (25, 1, 8), (25, 2, 16), (38, 2, 8), (80, 2, 8),
        (120, 1, 1), (122, 1, 1), (127, 3, 3)
    ]
    for (pc, lsb, bank) in shared {
        let target = SoundFontAddress(bank: bank, program: UInt16(pc))
        s.send(Wire.select(121, lsb, pc))
        #expect(s.selection()?.resolution == .alias)
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.lsb == lsb)
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.resolution == .alias)
    }
    // Matching the bank alone, a word inside a longer label, or a GS-only
    // effect in a neighboring bank must not select an unrelated voice.
    let unsupported: [(UInt8, UInt8)] = [
        (14, 1), (24, 2), (38, 1), (80, 1), (122, 2), (123, 4), (124, 7), (127, 127)
    ]
    for (pc, lsb) in unsupported {
        s.send(Wire.select(121, lsb, pc))
        #expect(s.selection()?.resolution == .fallback)
        #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: UInt16(pc)))
    }
}

@Test func gm2RuleOverridesPackedPresetWhichOverridesAlias() throws {
    let flat = SoundFontAddress(bank: 1, program: 122)
    let packed = SoundFontAddress(bank: 15489, program: 122)
    let font = try Fixture.bank(Fixture.sf2(patches: [
        Wire.patch(0, 122, "Water"), Wire.patch(1, 122, "Rain"),
        Wire.patch(Int(packed.bank), 122, "New rain", high: true)
    ]))
    let s = try Synthesizer(soundFont: font)
    let msg = gm2On + Wire.select(121, 1, 122)
    s.send(msg)
    #expect(s.selection()?.target == packed)
    #expect(s.selection()?.resolution == .exact)
    try s.configure(.init(mappings: [.init(map: .gm2, variation: 1, program: 122, target: flat)]))
    s.send(msg)
    #expect(s.selection()?.target == flat)
    #expect(s.selection()?.resolution == .rule)
    let ready = try font.preparing([flat])
    let subset = try Synthesizer(soundFont: ready)
    subset.send(msg)
    #expect(subset.selection()?.target == flat)
    #expect(subset.selection()?.resolution == .alias)
}

@Test func gm2RejectsIdenticalLabelsInTheMelodicBank() throws {
    let font = try Fixture.bank(Fixture.sf2(patches: [
        Wire.patch(0, 14, "Church Bell"), Wire.patch(8, 14, "Church Bell")
    ]))
    let s = try Synthesizer(soundFont: font, configuration: .init(profile: .gm2))
    s.send(Wire.select(121, 1, 14))
    #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 14))
    #expect(s.selection()?.resolution == .fallback)
}

@Test func gm2ChecksTheWholeDrumMirrorBeforeSkippingIt() throws {
    var patches = [Fixture.drum]
    for bank in [0, kits] {
        for pc in 0..<128 {
            patches.append(Wire.patch(bank, pc, "Voice \(pc)", high: bank == kits && pc == 127))
        }
    }
    let s = try Fixture.synth(Fixture.sf2(patches: patches))
    s.send(gm2On)
    #expect(s.selection(channel: 9)?.target == SoundFontAddress(bank: 15360, program: 0))
}

@Test func gm2PackedSelectionUsesTheFullBankForEveryProgram() throws {
    var patches = [Fixture.piano, Fixture.drum]
    for bank in [kits] + Array(instruments...(instruments + 9)) {
        for pc in 0..<128 {
            patches.append(Wire.patch(bank, pc, "Packed \(bank) \(pc)"))
        }
    }
    let s = try Fixture.synth(Fixture.sf2(patches: patches))
    s.send(gm2On)
    for msb in UInt8(120)...121 {
        for lsb in UInt8(0)...(msb == 120 ? 0 : 9) {
            let bank = UInt16(msb) << 7 | UInt16(lsb)
            for pc in UInt8(0)...127 {
                s.send(Wire.select(msb, lsb, pc))
                let selection = try #require(s.selection())
                #expect(selection.kind == (msb == 120 ? .drum : .melodic))
                #expect(selection.target == SoundFontAddress(bank: bank, program: UInt16(pc)))
                #expect(selection.resolution == .exact)
            }
        }
    }
}

@Test func gm2NewAssignmentsLeaveSoundingVoicesAndControlsIntact() throws {
    let bank = try gm2Bank()
    let a = try Synthesizer(soundFont: bank)
    let b = try Synthesizer(soundFont: bank)
    for s in [a, b] {
        s.send(gm2On + [0xb0, 7, 84, 10, 41, 11, 105, 0xe0, 0, 78, 0x90, 63, 106])
    }
    #expect(a.render(frames: 277) == b.render(frames: 277))
    a.send(Wire.select(121, 1, 0))
    #expect(a.render(frames: 512) == b.render(frames: 512))
    a.send(Wire.select(120, 0, 8))
    #expect(a.render(frames: 384) == b.render(frames: 384))
    a.send(Wire.select(121, 3, 0))
    for s in [a, b] { s.send([0x90, 71, 96]) }
    #expect(a.render(frames: 512) == b.render(frames: 512))
    #expect(a.activeVoices == 2)
}
