// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let gmOff: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 2, 0xf7]

@Test func gmOnOffRespectsTheAddressAndStartingProfile() throws {
    let bank = try Fixture.bank()
    for profile in [MIDIProfile.automatic, .gm, .sc88Pro, .xg, .mt32] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile, deviceNumber: 5))
        if profile == .xg {
            // GM On uses XG defaults on an explicitly selected XG
            // module. A restored GM1 session can still exit to XG.
            let gm = try Synthesizer(soundFont: bank, configuration: .init(profile: .gm))
            try s.restore(gm.snapshot())
        } else {
            s.send(Wire.gm)
        }
        #expect(s.selection()?.map == .gm)
        s.send([0x90, 69, 127, 0xf0, 0x7e, 0x10, 9, 2, 0xf7])
        s.send([0xf0, 0x7e, 0x7f, 9, 2, 0, 0xf7])
        #expect(s.activeVoices == 1)
        s.send([0xf0, 0x7e, 0x15, 0xf8, 9])
        s.send([2, 0xf7])
        #expect(s.selection(channel: 1)?.map == (profile == .gm ? .automatic : profile))
        #expect(s.activeVoices == 0)
        let previous = try s.snapshot()
        s.send(gmOff)
        #expect(try s.snapshot() == previous)
        s.reset()
        #expect(s.selection(channel: 1)?.map == profile)
    }
}

@Test func gmOffInGSDualModeOnlyReinitializesTheAddressedGroup() throws {
    let s = try Fixture.synth()
    s.send(Wire.gs([0, 0, 127, 1]))
    s.send([0xc0, 1, 0x90, 69, 127])
    s.send(Wire.gm + [0x90, 69, 127], port: .b)
    #expect(s.activeVoices == 2)
    #expect(s.selection(port: .b)?.map == .gm)
    s.send(gmOff, port: .b)
    #expect(s.selection(port: .b)?.map == .sc88Pro)
    #expect(s.selection()?.target?.program == 1)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
}

@Test func gmPercussionGroupsDoNotRequireSoundFontExclusiveClasses() throws {
    let s = try Fixture.synth(Fixture.sf2(patches: [Fixture.piano, Fixture.drum, Wire.patch(128, 8, "Kit")]))
    for program: UInt8 in [0, 8] {
        s.send(Wire.gm + [0xc9, program])
        let state = try s.snapshot()
        s.reset()
        try s.restore(state)
        s.send([0x99, 46, 120, 81, 110, 35, 100])
        _ = s.render(frames: 300)
        #expect(s.activeVoices == 3)
        // Pedal/closed hat replace open hat. Mute triangle replaces open.
        // The kick and the same note on another part must not be choked.
        s.send([0x90, 46, 100, 0x99, 44, 120, 80, 120, 42, 120])
        _ = s.render(frames: 500)
        #expect(s.activeVoices == 4)
        s.send([0x99, 46, 110, 81, 110])
        _ = s.render(frames: 500)
        #expect(s.activeVoices == 4)
    }
    s.reset()
    s.send([0x99, 46, 120, 42, 120, 80, 120, 81, 120])
    _ = s.render(frames: 500)
    #expect(s.activeVoices == 4)
}

@Test func gmDataEntryDoesNotLeakToThePreviousParameter() throws {
    for cancel: [UInt8] in [[99, 1, 98, 8], [101, 127, 100, 127], [121, 0]] {
        let s = try Fixture.synth()
        s.send(Wire.gm + [0xb0, 101, 0, 100, 2, 6, 76] + cancel + [6, 52, 0x90, 69, 127])
        #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
    }
}

@Test func gmResetRestoresTheFullChannelSetAndKeepsProgramDuringSustain() throws {
    let s = try Fixture.synth(polyphony: 64)
    var sequence = [UInt8]()
    for i in UInt8(0)..<16 {
        sequence += [0xb0 | i, 7, 0, 10, 30, 11, 24, 64, 127, 0xc0 | i, 1, 0x90 | i, 69, 127]
    }
    s.send(sequence)
    #expect(s.activeVoices == 16)
    s.send(Wire.gm)
    #expect(s.activeVoices == 0)
    for ch in UInt8(0)..<16 {
        let pick = try #require(s.selection(channel: ch))
        #expect(pick.kind == (ch == 9 ? .drum : .melodic))
        #expect(pick.program == 0)
    }
    s.send([0xb0, 64, 127, 0x90, 69, 110, 69, 0, 0xc0, 1])
    let held = s.render(frames: 4400)
    #expect(abs(frequency(held) - 440) < 1)
    #expect(abs(peak(held) - peak(held, channel: 1)) < 0.00001)
    s.send([0xb0, 123, 0])
    _ = s.render(frames: 1500)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 121, 0])
    _ = s.render(frames: 1500)
    #expect(s.activeVoices == 0)
    s.send([0x90, 69, 110])
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
}
