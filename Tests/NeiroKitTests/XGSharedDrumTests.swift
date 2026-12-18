// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func makeDrums() throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(128, 8, "Room", high: true),
        Wire.patch(126, 0, "SFX Kit")
    ]))
    return try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: .xg))
}

private func join(_ part: UInt8, setup: UInt8 = 0) -> [UInt8] {
    Wire.xg([8, part, 7, setup + 2])
}

private func play(_ ch: UInt8) -> [UInt8] {
    [0xb0 + ch, 91, 0, 93, 0, 94, 0, 0x90 + ch, 69, 127]
}

@Test func xgSharedDrumProgramFollowsOtherPortsAndKeepsPartState() throws {
    let s = try makeDrums()
    // B2 joins A10's DrumS1. B10 keeps DrumS3.
    s.send(join(17) + [0xc9, 8])
    let room = SoundFontAddress(bank: 128, program: 8)
    #expect(s.selection(channel: 1, port: .b)?.target == room)
    #expect(s.selection(channel: 9)?.target == room)
    #expect(s.selection(channel: 9, port: .b)?.target?.program == 0)
    s.send(play(1), port: .b)
    #expect(abs(frequency(s.render(frames: 8192)) - 880) < 1)
    s.send([0xb1, 120, 0, 7, 0], port: .b)
    s.send(Wire.xg([8, 17, 3, 0]))
    #expect(s.selection(channel: 9)?.target?.program == 0)
    s.send(play(1), port: .b)
    #expect(peak(s.render(frames: 2048)) == 0)
    s.send(play(9))
    #expect(abs(frequency(s.render(frames: 8192)) - 440) < 1)
}

@Test func xgSharedDrumProgramInitializesEditsButJoiningAndIgnoredRequestsDoNot() throws {
    let s = try makeDrums()
    let mute = Wire.xg([0x30, 69, 2, 0])
    let edit = Wire.xg([0x30, 69, 0x20, 0]) + Wire.xg([0x30, 69, 0x60, 80])
    let saved = try s.snapshot()
    s.send(mute + edit + join(1))
    s.send(play(1))
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send([0xc1, 77]) // Missing kit, retain the valid one.
    #expect(s.selection(channel: 1)?.resolution == .retained)
    #expect(s.selection(channel: 9)?.resolution != .retained)
    s.send(play(9))
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send([0xc1, 0]) // Same kit, accepted program change.
    #expect(try s.snapshot().count == saved.count)
    s.send(play(9))
    #expect(abs(frequency(s.render(frames: 8192)) - 440) < 1)
}

@Test func xgSharedDrumAddressSurvivesWhenLastPartDetachesAndAfterRestore() throws {
    let s = try makeDrums()
    s.send(join(3, setup: 3) + [0xc3, 8])
    s.send(Wire.xg([0x33, 69, 0, 52]) + Wire.xg([8, 3, 7, 0]))
    let copy = try makeDrums()
    try copy.restore(s.snapshot())
    for synth in [s, copy] {
        synth.send(join(4, setup: 3))
        #expect(synth.selection(channel: 4)?.target?.program == 8)
        synth.send(play(4))
        #expect(abs(frequency(synth.render(frames: 8192)) - 440) < 1)
    }
    #expect(try copy.snapshot() == s.snapshot())
}

@Test func xgSharedDrumSFXKeepsOrdinaryFallbackAndPendingBankSelect() throws {
    let s = try makeDrums()
    s.send(join(1) + [0xc9, 8] + join(2))
    // Prepare part 2's next bank before part 3 changes the shared kit.
    s.send([0xb1, 0, 0, 32, 0] + Wire.select(126, 0, 0, channel: 2))
    #expect(s.selection(channel: 9)?.kind == .sfxKit)
    #expect(s.selection(channel: 1)?.target?.bank == 126)
    s.send([0xc1, 0])
    #expect(s.selection(channel: 1)?.kind == .melodic)
    #expect(s.selection(channel: 9)?.kind == .sfxKit)
    s.send(join(4))
    #expect(s.selection(channel: 4)?.kind == .sfxKit)
    s.send([0xc9, 77])
    #expect(s.selection(channel: 9)?.resolution == .retained)
    #expect(s.selection(channel: 4)?.target?.program == 8)
    #expect(s.selection(channel: 1)?.target?.bank == 0)
}
