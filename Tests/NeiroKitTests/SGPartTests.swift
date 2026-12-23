// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let sg = Wire.select(82, 0, 20)
private let normal = Wire.select(0, 0, 52)
private let first: [UInt8] = [0x90, 57, 96]
private let second: [UInt8] = [0x90, 69, 96]
private let rule = MIDIMapping(map: .xg, kind: .sg, program: 20, target: .init(bank: 0, program: 52))

private func assignSG(_ part: UInt8, slot: UInt8 = 0) -> [UInt8] {
    Wire.xg([0x70, 1, slot, part])
}

private func bankSG(_ layers: Int = 1) throws -> SoundFont {
    let gates = [(43, 57 + 69 * 256), (44, 50 + 127 * 256)]
    let zone = Fixture.Zone(generators: gates + Fixture.base + [(53, 0)])
    return try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 52, "Choir"), Wire.patch(82 << 7, 20, "Melody"), Fixture.drum
    ], zones: Array(repeating: zone, count: layers)))
}

private func playerSG(_ profile: MIDIProfile = .xg, layers: Int = 1, mapped: Bool = true) throws -> Synthesizer {
    let config = MIDIConfiguration(profile: profile, mappings: mapped ? [rule] : [])
    let s = try Synthesizer(soundFont: bankSG(layers), sampleRate: 44_000, configuration: config)
    s.send([0xb0, 91, 0, 93, 0])
    return s
}

@Test func sgMelodyReplacesOnlyThePreviousStrikeAndKeepsAllNewLayers() throws {
    for mapped in [true, false] {
        for setup in [[UInt8](), assignSG(0)] {
            let s = try playerSG(layers: 2, mapped: mapped)
            s.send(setup + sg + first)
            _ = s.render(frames: 512)
            #expect(s.activeVoices == 2)
            s.send(second)
            _ = s.render(frames: 256)
            #expect(s.activeVoices == 2)
            s.send([0x80, 57, 0])
            #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
            s.send([0x90, 69, 0])
            _ = s.render(frames: 1024)
            #expect(s.activeVoices == 0)
        }
    }
}

@Test func sgUnplayableStrikeKeepsTheCurrentNoteAndEarlierTailsCannotTakeTheGate() throws {
    let s = try playerSG()
    s.send(assignSG(0) + sg + first)
    _ = s.render(frames: 512)
    s.send([0x90, 81, 100, 69, 1])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    // Both keys are down when the newer one is released.
    s.send(second)
    _ = s.render(frames: 64)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func sgStrikeOverridesPedalButDoesNotStealAnOrdinaryNoteUsingTheSamePreset() throws {
    for cc: UInt8 in [64, 66] {
        let s = try playerSG()
        s.send(assignSG(0) + normal + [0x90, 60, 100] + sg + first)
        _ = s.render(frames: 512)
        s.send([0xb0, cc, 127, 0x80, 57, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 2)
        s.send(second)
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 2)
        s.send(normal + assignSG(127))
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 1)
        s.send([0xb0, cc, 0, 0x80, 60, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 0)
    }
}

@Test func sgPortamentoDoesNotTransferOwnershipToOrFromTheSameOrdinaryPreset() throws {
    for fromSG in [false, true] {
        let s = try playerSG()
        s.send(assignSG(0) + (fromSG ? sg : normal) + first)
        _ = s.render(frames: 512)
        s.send((fromSG ? normal : sg) + [0xb0, 84, 57] + second)
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 2)
        s.send(assignSG(127))
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 1)
        #expect(abs(frequency(s.render(frames: 4096)) - (fromSG ? 440 : 220)) < 1)
    }
}

@Test func sgAssignmentsApplyToDestinationPartsAndDropOnlyTheLastBinding() throws {
    let s = try playerSG()
    let other = Wire.select(82, 0, 20, channel: 1)
    s.send(sg + first + other + [0x91, 69, 96])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.send(assignSG(0))
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    #expect(s.noteTarget(key: 69, velocity: 96, channel: 1) == nil)
    #expect(s.selection(channel: 1)?.kind == .sg)
    s.send(assignSG(0, slot: 7) + assignSG(1))
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    s.send([0x91, 69, 96])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.send(assignSG(127, slot: 7) + first)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(assignSG(127) + [0x91, 69, 96])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 0)
}

@Test func sgRouteFollowsTheReceiveChannelAcrossPorts() throws {
    let s = try playerSG()
    s.send(sg + assignSG(0) + Wire.xg([8, 0, 4, 0x15]) + Wire.xg([8, 21, 4, 127]))
    s.send(first)
    #expect(s.activeVoices == 0)
    s.send([0x95, 57, 96, 69, 96], port: .b)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    s.send([0x85, 57, 0, 69, 0], port: .b)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func sgAssignmentChecksFormatAndKeepsNoteFilterSeparate() throws {
    for profile in MIDIProfile.allCases {
        let s = try playerSG(profile)
        s.send([0xf0, 0x7d, 0xf7])
        let before = try s.snapshot()
        for invalid in [
            assignSG(16), assignSG(126), assignSG(0, slot: 8), Wire.xg([0x71, 1, 0, 1]),
            Wire.xg([0x70, 1, 0]), Wire.xg([0x70, 1, 0, 0, 0]), Wire.xg([0x70, 1, 0, 2], id: 0x11)
        ] {
            s.send(invalid)
            #expect(try s.snapshot() == before)
        }
        s.send(assignSG(15, slot: 7))
        let assigned = try s.snapshot()
        #expect((assigned != before) == (profile == .xg))
        s.send(Wire.xg([0x71, 1, 7, 127]))
        #expect(try s.snapshot() == assigned)
    }
}

@Test func sgExplicitOffAndImplicitMelodySurviveSnapshotsAndReset() throws {
    let a = try playerSG(), b = try playerSG()
    a.send(Wire.xgOn + sg)
    let legacy = try a.snapshot()
    a.send(assignSG(127))
    let off = try a.snapshot()
    #expect(legacy != off)
    try b.restore(off)
    #expect(try b.snapshot() == off)
    #expect(b.noteTarget(key: 69, velocity: 96) == nil)
    try b.restore(legacy)
    #expect(try b.snapshot() == legacy)
    #expect(b.noteTarget(key: 69, velocity: 96) != nil)
    for reset in [Wire.xgOn, Wire.xg([0, 0, 0x7f, 0]), Wire.gsReset + Wire.xgOn] {
        b.send(assignSG(127) + reset + sg + second)
        #expect(b.activeVoices == 1)
    }
}

@Test func sgConnectedLayersKeepTheGateAndARepeatedStrikeDoesNotExtendTheFade() throws {
    let s = try playerSG(layers: 2)
    s.send(sg + first)
    _ = s.render(frames: 512)
    s.send([0xb0, 84, 57] + second)
    _ = s.render(frames: 1)
    #expect(s.activeVoices == 2)
    s.send([0x80, 57, 0])
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(first)
    _ = s.render(frames: 161)
    #expect(s.activeVoices == 4)
    s.send([0x90, 61, 96])
    _ = s.render(frames: 80)
    #expect(s.activeVoices == 4)
    _ = s.render(frames: 160)
    #expect(s.activeVoices == 2)
}

@Test func sgLiveAndFileAgreeAtOverlappingNotesAndAssignmentChanges() throws {
    let bank = try bankSG(2)
    let config = MIDIConfiguration(mappings: [rule])
    let input: [(Int, [UInt8])] = [
        (0, Wire.xgOn), (0, assignSG(0)), (0, [0xb0, 0, 82, 0xb0, 32, 0, 0xc0, 20]),
        (3, first), (211, second), (299, [0x80, 57, 0]), (911, assignSG(127)),
        (997, first), (1432, assignSG(0)), (1441, second), (1653, [0x90, 69, 0])
    ]
    let events: [MIDIFile.Event] = input.map { .init(time: Double($0.0) / 48_000, bytes: $0.1, port: 0) }
    let file = try MIDIFile(events: events, duration: 0.0625)
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let offline = try MIDIRenderer(file: file, soundFont: bank, tail: 0, configuration: config)
    var expected = [Float](repeating: .nan, count: offline.totalFrames * 2)
    let got = expected.withUnsafeMutableBufferPointer { offline.render(into: $0) }
    #expect(got == offline.totalFrames)
    var position = 0
    for (end, bytes) in input + [(got, [])] {
        while position < end {
            let n = min(end - position, 64)
            var actual = [Float](repeating: .nan, count: n * 2)
            actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
            #expect(actual.elementsEqual(expected[(position * 2)..<((position + n) * 2)]))
            position += n
        }
        if bytes.first == 0xf0 { #expect(live.sendSystemExclusive(bytes)) }
        else if !bytes.isEmpty { #expect(live.sendChannelMessages(bytes)) }
    }
    #expect(live.overruns == 0)
    #expect(peak(expected) > 0.01)
}

@Test func sgAssignmentInvalidatesAFullPoolBeforeAnotherAttackInTheSameFrame() throws {
    let config = MIDIConfiguration(profile: .xg, mappings: [rule])
    let s = try Synthesizer(soundFont: bankSG(), polyphony: 128, configuration: config)
    // Compare release state and age without the default XG part reservations.
    for part: UInt8 in 0..<32 { s.send(Wire.xg([8, part, 0, 0])) }
    s.send(assignSG(0) + sg)
    // Put SG at the far end of the pool, away from the oldest strikes.
    var count = 0
    for ch: UInt8 in 1...11 where ch != 9 {
        for key: UInt8 in 57...69 where count < 127 {
            s.send([0x90 | ch, key, 96])
            count += 1
        }
    }
    s.send(first)
    _ = s.render(frames: 512)
    try #require(s.activeVoices == 128)
    // Fill the replacement cache, detach SG and send one more attack
    // without rendering in between. Reuse the fading layer first.
    s.send([0x9c, 57, 96, 58, 96, 59, 96])
    s.send(assignSG(127))
    s.send([0x9c, 60, 96])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 128)
}

@Test func sgBankChangeWaitsForTheProgramAndDoesNotDetachAnEarlierGate() throws {
    let s = try playerSG()
    s.send(normal + assignSG(127) + [0xb0, 0, 82, 32, 0])
    #expect(s.selection()?.kind == .melodic)
    s.send(first + [0xc0, 20])
    #expect(s.selection()?.kind == .sg)
    #expect(s.noteTarget(key: 69, velocity: 96) == nil)
    s.send([0xb0, 0, 0, 32, 0] + second)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send([0xc0, 52] + second)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.send([0x80, 57, 0])
    _ = s.render(frames: 1024)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
}

@Test func sgAndOrdinaryNotesKeepIndependentGatesEvenAtTheSamePitch() throws {
    for fromSG in [false, true] {
        let s = try playerSG()
        s.send((fromSG ? sg : normal) + first)
        _ = s.render(frames: 512)
        s.send((fromSG ? normal : sg) + first)
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 2)
        s.send([0x80, 57, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 1)
        s.send([0x90, 57, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 0)
    }
}

@Test func sgMonoPartDoesNotRestartAFadeWhenMoreNotesArrive() throws {
    let mono: [[UInt8]] = [[0xb0, 126, 1], Wire.xg([8, 0, 5, 0])]
    for mode in mono {
        for change in [false, true] {
            let s = try playerSG(layers: 2)
            s.send(sg + mode + first)
            _ = s.render(frames: 512)
            s.send(second)
            _ = s.render(frames: 161)
            #expect(s.activeVoices == 4)
            if change { s.send(normal) }
            s.send([0x90, 61, 96])
            // At 44 kHz the first pair must disappear after 220 frames
            // measured from the second attack, even in explicit mono mode.
            _ = s.render(frames: 80)
            #expect(s.activeVoices == 4)
            _ = s.render(frames: 160)
            #expect(s.activeVoices == 2)
        }
    }
}
