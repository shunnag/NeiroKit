// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func instrument(_ profile: MIDIProfile, zones: [Fixture.Zone] = [.init(generators: Fixture.base + [(53, 0)])],
                        limit: Int = 16) throws -> Synthesizer {
    let s = try Synthesizer(soundFont: Fixture.bank(Fixture.sf2(zones: zones)), sampleRate: 44_000,
                            polyphony: limit, configuration: .init(profile: profile))
    s.send([0xb0, 91, 0, 93, 0, 5, 84])
    return s
}

private let start: [UInt8] = [0x90, 69, 104]
private let change: [UInt8] = [0xb0, 84, 69, 0x90, 81, 104]

@Test func portamentoGSConnectsTheSoundingKeyWithoutAnAttackAndMovesItsGate() throws {
    for profile: MIDIProfile in [.sc55Map, .sc88, .sc88Pro] {
        let s = try instrument(profile)
        s.send(start)
        _ = s.render(frames: 49_711)
        s.send(change + [0x80, 69, 64])
        #expect(s.activeVoices == 1)
        let beginning = frequency(s.render(frames: 1_024))
        #expect(beginning > 439 && beginning < 454)
        _ = s.render(frames: 12_547)
        let middle = frequency(s.render(frames: 1_024))
        #expect(middle > 610 && middle < 635)
        _ = s.render(frames: 14_080)
        #expect(abs(frequency(s.render(frames: 2_048)) - 880) < 1)
        s.send([0x80, 81, 0])
        _ = s.render(frames: 1_024)
        #expect(s.activeVoices == 0)
    }
}

@Test func portamentoGSSourceWithoutAVoiceUsesTheTimeAndIsConsumedOnce() throws {
    let s = try instrument(.sc88Pro)
    s.send([0xb0, 84, 69])
    let state = try s.snapshot()
    s.reset()
    try s.restore(state)
    s.send([0x90, 81, 104])
    let beginning = frequency(s.render(frames: 1_024))
    #expect(beginning > 439 && beginning < 454)
    s.send([0xb0, 120, 0, 0x90, 81, 104])
    #expect(abs(frequency(s.render(frames: 2_048)) - 880) < 1)
}

@Test func portamentoXGSourceJumpsEvenWithThePedalAndWithoutAHeldKey() throws {
    for profile: MIDIProfile in [.xg, .xgLite, .xgLiteExtended] {
        for held in [false, true] {
            let s = try instrument(profile)
            s.send([0xb0, 65, 127])
            if held {
                s.send(start)
                _ = s.render(frames: 1_231)
            }
            s.send(change)
            #expect(s.activeVoices == 1)
            #expect(abs(frequency(s.render(frames: 2_048)) - 880) < 1)
            s.send([0x80, 81, 0])
            _ = s.render(frames: 1_024)
            #expect(s.activeVoices == 0)
            s.send(start)
            let after = frequency(s.render(frames: 1_024))
            #expect(after > 855 && after < 882)
        }
    }
}

@Test func portamentoXGReceiveSwitchDoesNotBlockCC84ButResetControllersClearsIt() throws {
    for clear in [false, true] {
        let s = try instrument(.xg)
        s.send(start)
        _ = s.render(frames: 1_027)
        s.send(Wire.xg([8, 0, 0x3d, 0]) + [0xb0, 84, 69])
        if clear { s.send([0xb0, 121, 0]) }
        s.send([0x90, 81, 104])
        #expect(s.activeVoices == (clear ? 2 : 1))
    }
}

@Test func portamentoHeldLayersRetainTheirAttackPhaseAndGainAcrossSlots() throws {
    let layers = (0..<66).map { _ in Fixture.Zone(generators: Fixture.base + [(53, 0)]) }
    let s = try instrument(.xg, zones: layers, limit: 67)
    s.send(start)
    _ = s.render(frames: 1_125)
    s.send([0xb0, 84, 69, 0x90, 81, 1, 0x80, 69, 0])
    let held = s.render(frames: 1_024)
    #expect(s.activeVoices == 66)
    #expect(held[0] > 0.1)
    #expect(abs(frequency(held) - 880) < 1)
    s.send([0x80, 81, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

@Test func portamentoXGLegatoUsesThePedalTimeInMonoMode() throws {
    let s = try instrument(.xg)
    s.send([0xb0, 126, 0, 65, 127] + start)
    _ = s.render(frames: 36_863)
    s.send([0x90, 81, 104, 0x80, 69, 0])
    #expect(s.activeVoices == 1)
    let beginning = frequency(s.render(frames: 1_024))
    #expect(beginning > 439 && beginning < 455)
    _ = s.render(frames: 30_000)
    #expect(abs(frequency(s.render(frames: 2_048)) - 880) < 1)
    s.send([0x80, 81, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

@Test func portamentoXGControlDoesNotJoinVLNotes() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(0, 73, "Flute")
    ]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    s.send(Wire.select(97, 113, 73) + start)
    #expect(s.selection()?.kind == .vl)
    _ = s.render(frames: 1_024)
    s.send(change)
    #expect(s.activeVoices == 2)
}

@Test func portamentoLeavesOtherPartsAndOtherStrikesOfTheSameKeyAlone() throws {
    let s = try instrument(.sc88Pro)
    s.send(start + start)
    s.send(start, port: .b)
    _ = s.render(frames: 917)
    s.send(change)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 2)
    s.send([0x80, 81, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 1)
    s.send([0x80, 69, 0], port: .b)
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

@Test func portamentoPedalHeldSourceFollowsItsNewKeyAndASecondSlideStartsInFlight() throws {
    let s = try instrument(.sc88Pro)
    s.send(start + [0xb0, 64, 127, 0x80, 69, 0])
    _ = s.render(frames: 611)
    s.send(change + [0xb0, 64, 0])
    _ = s.render(frames: 14_080)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 84, 81] + start)
    let turn = frequency(s.render(frames: 1_024))
    #expect(turn > 610 && turn < 630)
    _ = s.render(frames: 28_160)
    #expect(abs(frequency(s.render(frames: 2_048)) - 440) < 1)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

@Test func portamentoDoesNotBridgeAProgramChangeAReleaseOrAMissingKey() throws {
    let s = try instrument(.xg)
    for before: [UInt8] in [[0xc0, 1], [0x80, 69, 0]] {
        s.reset()
        s.send(start)
        _ = s.render(frames: 1_024)
        s.send(before + change)
        #expect(s.activeVoices == 2)
    }

    let zone = Fixture.Zone(generators: [(43, 69 * 257)] + Fixture.base + [(53, 0)])
    let gap = try instrument(.xg, zones: [zone])
    gap.send(start)
    _ = gap.render(frames: 213)
    gap.send(change)
    #expect(abs(frequency(gap.render(frames: 2_048)) - 440) < 1)
    gap.send([0x80, 69, 0])
    _ = gap.render(frames: 1_024)
    #expect(gap.activeVoices == 0)
}

@Test func portamentoKeepsForcedPitchAndCannotResurrectAStolenSource() throws {
    let zone = Fixture.Zone(generators: Fixture.base + [(46, 69), (53, 0)])
    let s = try instrument(.xg, zones: [zone], limit: 1)
    s.send(start)
    _ = s.render(frames: 183)
    s.send(change)
    #expect(abs(frequency(s.render(frames: 2_048)) - 440) < 1)
    s.send([0x91, 60, 104])
    _ = s.render(frames: 301)
    s.send([0xb0, 84, 81] + start)
    s.send([0x81, 60, 0, 0x80, 81, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 1)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

// CC121 must clear the switch without erasing the saved time or
// previous key. The pending source on XG would cause an instant jump.
private func checkGlideReset(_ profile: MIDIProfile) throws {
    for enabled in [false, true] {
        let s = try instrument(profile)
        s.send(start)
        _ = s.render(frames: 1_111)
        s.send([0x80, 69, 0, 0xb0, 65, 127])
        if profile == .xg { s.send([0xb0, 84, 57]) }
        s.send([0xb0, 121, 0])
        _ = s.render(frames: 2_048)
        if enabled { s.send([0xb0, 65, 127]) }
        s.send([0x90, 81, 104])
        let first = frequency(s.render(frames: 1_024))
        if enabled { #expect(first > 439 && first < 455) }
        else { #expect(abs(first - 880) < 1) }
    }
}

@Test func xgReceptionKeepsGlideTimeAcrossCC121ButReleasesThePedalAndSource() throws {
    try checkGlideReset(.xg)
}

@Test func gsReceptionKeepsGlideTimeButClearsThePedalOnControllerReset() throws {
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] { try checkGlideReset(profile) }
}

@Test func xgReceptionDoesNotLatchGlideControlsOnADrumPart() throws {
    // A drum cannot slide. Switch the same part back to melodic before
    // checking whether the controller wrote through to the next note.
    for rhythm: UInt8 in 1...5 {
        for pedal in [false, true] {
            let s = try instrument(.xg)
            s.send(Wire.xg([8, 0, 7, rhythm]))
            s.send(pedal ? [0xb0, 5, 0] : [0xb0, 65, 127])
            s.send(Wire.xg([8, 0, 7, 0]))
            if pedal { s.send([0xb0, 65, 127]) }
            s.send(start)
            _ = s.render(frames: 1_111)
            s.send([0x80, 69, 0])
            _ = s.render(frames: 2_048)
            s.send([0x90, 81, 104])
            let first = frequency(s.render(frames: 1_024))
            if pedal { #expect(first > 439 && first < 455) }
            else { #expect(abs(first - 880) < 1) }
        }
    }
}
