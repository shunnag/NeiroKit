// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func assign(_ board: UInt8, _ part: UInt8) -> [UInt8] {
    Wire.xg([0x70, 0, board, part])
}

private let flute = Wire.select(97, 113, 73)
private let dry: [UInt8] = [0xb0, 91, 0, 93, 0]
private let low: [UInt8] = [0x90, 57, 99]
private let mid: [UInt8] = [0x90, 69, 99]
private let high: [UInt8] = [0x90, 81, 99]

private func player(_ profile: MIDIProfile = .xg, layers: Int = 1, limit: Int = 32,
                    gates: [Fixture.Generator] = []) throws -> Synthesizer {
    let zone = Fixture.Zone(generators: gates + Fixture.base + [(53, 0)])
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 73, "Flute"), Fixture.drum, Wire.patch(81 * 128 + 112, 73, "VL")
    ], zones: Array(repeating: zone, count: layers)))
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: limit,
                            configuration: .init(profile: profile))
    s.send(dry)
    return s
}

@Test func vlBoardLatestStrikeKeepsItsOwnGateAndDoesNotRecallAnOlderPolyKey() throws {
    let s = try player()
    s.send(assign(0, 0) + flute + low)
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send(mid)
    let tail = s.render(frames: 256)
    #expect(peak(tail) > 0.01)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
    s.send(high + [0x80, 57, 0])
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
}

@Test func vlBoardGroupsLayersAndSurvivesSlotReuse() throws {
    for layers in [1, 2, 33] {
        let s = try player(layers: layers, limit: layers * 3)
        s.send(flute + assign(1, 0) + assign(1, 0) + assign(7, 0))
        s.send(low + mid + high)
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 2 * layers)
        s.send([0x80, 57, 0, 81, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == layers)
        s.send(low + high)
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 2 * layers)
        s.send([0x80, 57, 0])
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == layers)
        #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
    }
}

@Test func vlBoardReassignmentAndOffAffectOnlyThePreviousPart() throws {
    let s = try player()
    s.send(assign(0, 0) + assign(1, 0) + flute)
    s.send(Wire.select(81, 112, 73, channel: 1) + low + mid)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 2)
    s.send(assign(1, 1) + [0x91, 57, 90, 81, 90])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 2)
    s.send(assign(1, 127))
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(assign(0, 127) + [0x80, 57, 0])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
    s.send(low + mid)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 2)
}

@Test func vlBoardHonorsEightSlotsAndMonoOverrulesTheirCombinedCapacity() throws {
    let s = try player()
    for slot: UInt8 in 0..<8 { s.send(assign(slot, 0)) }
    s.send(flute)
    for key: UInt8 in 61...69 { s.send([0x90, key, 90]) }
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 8)
    for key: UInt8 in 62...68 { s.send([0x80, key, 0]) }
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 126, 0] + low + mid + high)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
}

@Test func vlBoardPedalsDoNotResurrectVoicesAndHeldKeysOutrankReleaseTails() throws {
    for cc: UInt8 in [64, 66] {
        let s = try player()
        s.send(flute + assign(0, 0) + low)
        _ = s.render(frames: 512)
        s.send([0xb0, cc, 127, 0x80, 57, 0])
        _ = s.render(frames: 1024)
        // Hold 1 keeps the VL note down. Sostenuto does not.
        #expect(s.activeVoices == (cc == 64 ? 1 : 0))
        s.send(mid)
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 1)
        s.send([0xb0, cc, 0] + assign(1, 0) + high)
        _ = s.render(frames: 512)
        s.send([0x80, 81, 0] + assign(1, 127))
        _ = s.render(frames: 300)
        #expect(s.activeVoices == 1)
        #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    }
}

@Test func vlBoardIgnoresUnplayableNotesAndNonVLStrikesOnTheSamePart() throws {
    let s = try player(gates: [(43, 57 + 69 * 256), (44, 50 + 127 * 256)])
    s.send(assign(0, 0) + mid + flute + low)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 2)
    s.send(high + [0x90, 57, 1])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 2)
    s.send(Wire.select(0, 0, 73) + assign(0, 127))
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
}

@Test func vlBoardChecksMessageProfileTypeAddressAndLength() throws {
    for profile in MIDIProfile.allCases {
        let s = try player(profile)
        // A SysEx also ends the running status from the dry controls.
        s.send([0xf0, 0x7d, 0xf7])
        let before = try s.snapshot()
        for message in [
            assign(8, 0), assign(127, 0), assign(0, 16), assign(0, 126),
            Wire.xg([0x70, 2, 0, 2]), Wire.xg([0x70, 0, 0, 0], id: 0x11),
            Wire.xg([0x70, 0, 0]), Wire.xg([0x70, 0, 0, 0, 1])
        ] {
            s.send(message)
            #expect(try s.snapshot() == before)
        }
        s.send(assign(7, 15))
        let after = try s.snapshot()
        #expect((before != after) == (profile == .xg))
        s.send(assign(7, 127))
        #expect(try s.snapshot() == before)
    }
}

@Test func vlBoardFollowsPartReceiveRoutingAndResets() throws {
    let s = try player()
    s.send(assign(0, 0) + Wire.xg([8, 0, 4, 0x15]) + flute)
    s.send(Wire.select(97, 113, 73, channel: 5), port: .b)
    s.send([0x95, 57, 90, 69, 90], port: .b)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 3)
    for reset in [Wire.xgOn, Wire.xg([0, 0, 0x7f, 0]), Wire.gsReset + Wire.xgOn] {
        s.send(assign(0, 0) + reset + flute + low + mid)
        _ = s.render(frames: 512)
        #expect(s.activeVoices == 2)
    }
    s.send(assign(0, 0))
    s.reset()
    s.send(flute + low + mid)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
}

@Test func vlBoardPortamentoCannotTransferExpressionBetweenVLAndOrdinaryVoices() throws {
    let s = try player()
    s.send([0xb0, 126, 0, 65, 127, 5, 0] + assign(0, 0) + Wire.select(0, 0, 73) + low)
    _ = s.render(frames: 2048)
    // The SF2 fallback is the very same preset as the ordinary flute.
    // A VL strike must nevertheless attach its own expression and gate.
    s.send(flute + mid)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    s.send(assign(0, 127))
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 0)
    s.send(assign(0, 0) + flute + mid)
    _ = s.render(frames: 1024)
    s.send(Wire.select(0, 0, 73) + high)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    s.send(assign(0, 127))
    #expect(peak(s.render(frames: 512)) > 0)
    #expect(s.activeVoices == 1)
}
private let monoVL: [UInt8] = [0xb0, 126, 0]
private let endMid: [UInt8] = [0x80, 69, 0]
private let endHigh: [UInt8] = [0x90, 81, 0]

@Test func vlMonoReturnsToTheLastDepressedKeyWithAndWithoutALegatoSlide() throws {
    for assignment in [[], assign(0, 0), assign(0, 0) + assign(1, 0)] {
        for pedal: UInt8 in [0, 127] {
            let s = try player(layers: 3)
            s.send(flute + assignment + monoVL + [0xb0, 65, pedal, 5, 0] + low)
            _ = s.render(frames: 1024)
            s.send(mid)
            _ = s.render(frames: 1024)
            #expect(s.activeVoices == 3)
            #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
            s.send(endMid)
            if pedal == 127 { #expect(s.activeVoices == 3) }
            else { #expect(s.activeVoices == 6) }
            _ = s.render(frames: 512)
            #expect(s.activeVoices == 3)
            #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
            s.send([0x80, 57, 0])
            _ = s.render(frames: 1024)
            #expect(s.activeVoices == 0)
        }
    }
}

@Test func vlMonoLeavesTheOriginalGateOnAnIntermediateReleaseOrAKeyGap() throws {
    let s = try player(gates: [(44, 40 + 127 * 256)])
    s.send(flute + Wire.xg([8, 0, 5, 0]) + low + mid + high)
    _ = s.render(frames: 512)
    s.send(endMid + [0x90, 92, 2, 92, 0])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
    s.send(endHigh)
    _ = s.render(frames: 512)
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(mid + low + mid + low + [0x80, 57, 0])
    _ = s.render(frames: 512)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(endMid)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func vlMonoRecallsVelocityExactlyOnceAndUsesTheCurrentPartLimits() throws {
    let s = try player()
    s.send(flute + monoVL + Wire.xg([8, 0, 12, 48]) + [0x90, 57, 83])
    _ = s.render(frames: 1024)
    let reference = peak(s.render(frames: 8192))
    #expect(reference > 0.01)
    s.send([0x90, 69, 126])
    _ = s.render(frames: 1024)
    s.send(endMid)
    _ = s.render(frames: 1024)
    #expect(abs(peak(s.render(frames: 8192)) - reference) < 0.001)
    s.send(mid + high)
    _ = s.render(frames: 512)
    // The middle key no longer belongs to this part.
    s.send(Wire.xg([8, 0, 16, 60]) + endHigh)
    _ = s.render(frames: 512)
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(endMid + [0x80, 57, 0])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func vlMonoReleaseOrderSpansTheEntireMIDIKeyboard() throws {
    let s = try player(limit: 2)
    s.send(flute + monoVL + [0xb0, 65, 127, 5, 0])
    for k: UInt8 in 0...127 { s.send([0x90, k, 99]) }
    for k: UInt8 in 1...126 where k != 69 { s.send([0x80, k, 0]) }
    s.send([0x80, 127, 0])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(endMid)
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
    s.send([0x80, 0, 0])
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func vlMonoHistoryCannotCrossANoteResetProgramOrPort() throws {
    for change in [
        [0xb0, 120, 0], [0xb0, 123, 0], [0xb0, 124, 0], [0xb0, 125, 0], monoVL,
        [0xb0, 127, 0] + monoVL, Wire.xg([8, 0, 5, 1]) + Wire.xg([8, 0, 5, 0]),
        Wire.xg([8, 0, 4, 17]) + Wire.xg([8, 0, 4, 0]),
        Wire.select(0, 0, 73) + flute, Wire.xgOn + flute + monoVL,
        assign(0, 127) + assign(0, 0)
    ] as [[UInt8]] {
        let s = try player()
        s.send(flute + assign(0, 0) + monoVL + low + mid)
        _ = s.render(frames: 1024)
        s.send(change + high)
        _ = s.render(frames: 1024)
        s.send(endHigh)
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 0)
    }
    for i in 0...4 {
        let s = try player()
        s.send(flute + monoVL + low + mid)
        _ = s.render(frames: 1024)
        switch i {
        case 0: s.releaseNotes()
        case 1: try s.restore(s.snapshot())
        case 2: s.send(0xfe); s.advance(frames: 13_201)
        case 3: s.reset(); s.send(flute + monoVL)
        default: #expect(s.select(bank: 0, program: 73)); s.send(flute)
        }
        s.send(high)
        _ = s.render(frames: 1024)
        s.send(endHigh)
        _ = s.render(frames: 1024)
        #expect(s.activeVoices == 0)
    }
}

@Test func vlMonoDoesNotRetriggerAStolenGateOrTouchAnotherPart() throws {
    let s = try player(limit: 1)
    s.send(flute + monoVL + low + mid)
    _ = s.render(frames: 512)
    s.send([0x91, 81, 102])
    _ = s.render(frames: 512)
    s.send(endMid)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
    s.send([0x81, 81, 0] + high)
    _ = s.render(frames: 512)
    s.send(endHigh)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

@Test func xgReceptionAppliesSostenutoToTheSoundingVoiceAcrossProgramChanges() throws {
    for useBoard in [false, true] {
        for vlFirst in [false, true] {
            let s = try player()
            if useBoard { s.send(assign(0, 0)) }
            if vlFirst { s.send(flute + low + Wire.select(0, 0, 0) + mid) }
            else { s.send(mid + flute + low) }
            _ = s.render(frames: 512)
            #expect(s.activeVoices == 2)
            s.send([0xb0, 66, 127, 0x80, 69, 0, 0x80, 57, 0])
            _ = s.render(frames: 2_048)
            #expect(s.activeVoices == 1)
            #expect(abs(frequency(s.render(frames: 4_096)) - 440) < 1)
            s.send([0xb0, 66, 0])
            _ = s.render(frames: 2_048)
            #expect(s.activeVoices == 0)
        }
    }
}

@Test func xgReceptionDoesNotRelatchSostenutoOrLoseItUnderHold1() throws {
    for firstUp: UInt8 in [64, 66] {
        let s = try player(layers: 2)
        // The middle key is the only one pressed at the rising edge.
        s.send(mid + [0xb0, 66, 64] + high + flute + low)
        _ = s.render(frames: 512)
        // A second nonzero value in the ON range is not a new press.
        s.send([0xb0, 66, 127, 64, 64, 123, 0])
        _ = s.render(frames: 2_048)
        #expect(s.activeVoices == 6)
        s.send([0xb0, firstUp, 63])
        _ = s.render(frames: 2_048)
        if firstUp == 64 {
            #expect(s.activeVoices == 2)
            #expect(abs(frequency(s.render(frames: 4_096)) - 440) < 1)
        } else {
            #expect(s.activeVoices == 6)
        }
        s.send([0xb0, 121, 0])
        _ = s.render(frames: 2_048)
        #expect(s.activeVoices == 0)
    }
}
