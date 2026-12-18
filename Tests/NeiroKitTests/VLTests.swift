// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

@Test func vlXGSubstitutesOnlyWhenRequested() throws {
    #expect(NEIRO_VL.rawValue == 4)
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum,
        Wire.patch(0, 73, "Flute"), Wire.patch(1, 0, "Variation"),
        Wire.patch(113, 73, "Unrelated"), Wire.patch(64, 73, "SFX")
    ]))
    for profile in [MIDIProfile.xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: profile))
        s.send(Wire.xgOn + Wire.select(0, 1, 0))
        s.send(Wire.select(97, 113, 73))
        let v = try #require(s.selection())
        #expect(v.map == profile && v.kind == .vl)
        #expect(v.msb == 97 && v.lsb == 113 && v.program == 73)
        #expect(v.target == .init(bank: 0, program: 73))
        #expect(v.resolution == .fallback && v.reason == .missingPreset)
        s.send([0xb0, 91, 0, 0x90, 69, 100])
        #expect(abs(frequency(s.render(frames: 4400)) - 440) < 1)
        s.send([0xb0, 120, 0])
        s.send(Wire.select(0, 127, 0))
        #expect(s.selection()?.target == .init(bank: 1, program: 0))
        for address in [Wire.select(81, 113, 73), Wire.select(33, 2, 73), Wire.select(97, 113, 74)] {
            s.send(address + [0x90, 69, 100])
            #expect(s.selection()?.kind == .vl)
            #expect(s.selection()?.target == nil)
            #expect(s.activeVoices == 0)
        }
        for address in [Wire.select(97, 0, 73), Wire.select(81, 120, 73), Wire.select(33, 5, 73)] {
            s.send(address)
            #expect(s.selection()?.reason == .unusedMSB)
        }
    }
}

@Test func packedVLAddressesAndMappingNamespaces() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(0, 73, "Flute"),
        Wire.patch((97 << 7) | 112, 73, "Packed bank"), Wire.patch(33 << 7, 73, "Board")
    ]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    for (msb, lsb): (UInt8, UInt8) in [(97, 112), (33, 0)] {
        s.send(Wire.select(msb, lsb, 73))
        #expect(s.selection()?.resolution == .exact)
        #expect(s.selection()?.target?.bank == UInt16(msb) * 128 + UInt16(lsb))
    }
    // Kind 4 needs a third bit in the rule key. Check for aliasing with
    // melodic variations in this profile and its neighbor.
    let target = SoundFontAddress(bank: 0, program: 1)
    let config = MIDIConfiguration(profile: .xg, mappings: [
        .init(map: .xg, kind: .vl, variation: 112, program: 73, target: target),
        .init(map: .xg, variation: 112, program: 73, target: nil),
        .init(map: .mt32, program: 73, target: nil),
        .init(map: .xg, kind: .vl, variation: 0, program: 73, target: target),
        .init(map: .xg, program: 73, target: .init(bank: 0, program: 0))
    ])
    try s.configure(config)
    for msb: UInt8 in [81, 97] {
        s.send(Wire.select(msb, 112, 73))
        #expect(s.selection()?.target == target)
        #expect(s.selection()?.resolution == .rule)
    }
    s.send(Wire.select(97, 117, 73))
    #expect(s.selection()?.target?.program == 0)
    #expect(s.selection()?.reason == .missingPreset)
    s.send(Wire.select(0, 112, 73))
    #expect(s.selection()?.target == nil)
    for bad in [MIDIMapping(map: .xg, kind: .vl, variation: 111, program: 73, target: target),
                MIDIMapping(map: .gm, kind: .vl, variation: 112, program: 73, target: target)] {
        #expect(throws: NeiroError.self) { try s.configure(.init(profile: .xg, mappings: [bad])) }
    }
}

@Test func vlFallbackKeepsXGPartShiftAndSnapshotAddress() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 42, "Cello")]))
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: .xg))
    #expect(try s.snapshot().first == 1)
    s.send(Wire.select(97, 112, 42, channel: 1) + Wire.xg([8, 1, 8, 52]))
    let saved = try s.snapshot()
    #expect(saved.first == 2)
    let r = try Synthesizer(soundFont: bank, sampleRate: 44_000)
    try r.restore(saved)
    #expect(r.selection(channel: 1) == s.selection(channel: 1))
    #expect(try r.snapshot() == saved)
    let play: [UInt8] = [0xb1, 91, 0, 0x91, 69, 100]
    s.send(play)
    r.send(play)
    let shifted = s.render(frames: 8800)
    #expect(abs(frequency(shifted) - 220) < 1)
    #expect(shifted.elementsEqual(r.render(frames: 8800)))
    s.send(Wire.xgOn)
    #expect(try s.snapshot().first == 1)
}

@Test func vlLowerBendMovesIndependentlyAndStaysWithTheSoundingVoice() throws {
    let s = try Fixture.synth()
    let note: [UInt8] = [0xb0, 91, 0, 0x90, 69, 108]
    let lower = Wire.xg([8, 0, 0x70, 52])
    let upper = Wire.xg([8, 0, 0x23, 71])
    s.send(Wire.xgOn + lower + Wire.select(97, 112, 0) + upper + note)
    #expect(s.selection()?.kind == .vl)
    s.send([0xe0, 0, 0])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send([0xe0, 127, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 659.26) < 1)
    // Program changes affect future notes. Do not change the current
    // key's model when it receives another bend.
    s.send(Wire.select(0, 0, 0) + [0xe0, 0, 0])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send([0xb0, 120, 0] + note)
    #expect(abs(frequency(s.render(frames: 4096)) - 293.66) < 1)
    s.send([0xb0, 120, 0] + Wire.select(97, 112, 0) + note)
    s.send(Wire.xg([8, 0, 0x23, 57]))
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
    s.send([0xe0, 127, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 293.66) < 1)
}

@Test func vlFilterDepthMatchesNRPNAndLeavesNormalXGVoicesAlone() throws {
    let zone = Fixture.Zone(generators: [(26, -3200)] + Fixture.base + [(53, 0)])
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    func play(_ bank: UInt8, _ edit: [UInt8]) -> [Float] {
        let address = Wire.select(bank, bank == 97 ? 112 : 0, 0)
        s.send(Wire.xgOn + edit + address + [0xb0, 91, 0, 0x90, 93, 120])
        return s.render(frames: 6144)
    }
    let depth = Wire.xg([8, 0, 0x71, 127])
    let dry = play(97, [])
    let positive = play(97, depth)
    let negative = play(97, Wire.xg([8, 0, 0x71, 0]))
    #expect(peak(Array(positive.prefix(192))) < 0.4 * peak(dry))
    #expect(!positive.elementsEqual(dry))
    #expect(!negative.elementsEqual(positive))
    #expect(positive == play(97, [0xb0, 99, 1, 98, 34, 6, 127]))
    #expect(dry == play(0, depth))
    #expect(dry == play(0, []))
    // Both snapshots should follow a SysEx, which clears running status.
    s.send(Wire.xg([8, 0, 0x70, 62]))
    let saved = try s.snapshot()
    s.send(Wire.xg([8, 0, 0x70, 39]) + Wire.xg([8, 0, 0x70, 89]))
    #expect(try s.snapshot() == saved)
}

@Test func vlUneditedLowerBendUsesTheWholeRPNRangeInBothDirections() throws {
    let s = try Fixture.synth()
    let range: [UInt8] = [0xb0, 101, 0, 100, 0, 6, 12, 38, 25]
    let note: [UInt8] = [0xb0, 91, 0, 0x90, 69, 100]
    let vl = Wire.select(97, 112, 0)
    func play(_ program: [UInt8], _ pitch: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + program + range + note + pitch)
        return s.render(frames: 8192)
    }
    for bend: [UInt8] in [[0xe0, 0, 0], [0xe0, 0, 32], [0xe0, 127, 127]] {
        #expect(play(vl, bend) == play(Wire.select(0, 0, 0), bend))
    }
    s.send(Wire.xgOn + range + Wire.xg([8, 0, 0x70, 62]) + vl)
    let state = try s.snapshot()
    s.send(Wire.xgOn)
    try s.restore(state)
    s.send(note + [0xe0, 0, 0])
    #expect(abs(frequency(s.render(frames: 8192)) - 391.995) < 1)
}
