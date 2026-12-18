// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

@Test func gsPacketLengthChecksumIDAndMapReset() throws {
    let s = try Synthesizer(soundFont: Wire.combined())
    s.send([0xc0, 1])
    let before = s.selection()
    var invalid = Wire.gsReset
    invalid[invalid.count - 2] ^= 1
    for data in [invalid, Wire.gs([0x40, 0, 0x7f, 0], id: 0x11),
                 Wire.gs([0x40, 0x11, 0, 8]), Wire.gs([0x40, 0x11, 0, 8, 3, 0]),
                 Wire.gs([0x40, 0, 0x7f, 0, 0]),
                 [0xf0] + [UInt8](repeating: 1, count: 1100) + [0xf7]] {
        s.send(data)
        #expect(s.selection() == before)
    }
    s.send(Wire.gs([0, 0, 0x7f, 0]))
    #expect(s.selection()?.target?.program == 0)
    s.send(Wire.gs([0x40, 0x11, 0, 8, 3]))
    #expect(s.selection()?.target == .init(bank: 8, program: 3))
    s.send(Wire.gs([0x40, 0x41, 1, 2]))
    #expect(s.selection()?.map == .sc88)
    s.send(Wire.gsReset + Wire.select(8, 0, 3))
    #expect(s.selection()?.map == .sc88)
    s.send(Wire.gs([0x40, 0x41, 0, 1]))
    #expect(s.selection()?.map == .sc55Map)
    s.reset()
    s.send(Wire.gsReset + Wire.select(8, 0, 3))
    #expect(s.selection()?.map == .sc88Pro)
}

@Test func resetAndLatchedBankSemantics() throws {
    let s = try Synthesizer(soundFont: Wire.combined())
    s.send(Wire.xgOn + [0xb0, 0, 64, 32, 0])
    #expect(s.selection()?.target == .init(bank: 0, program: 0))
    s.send([0xc0, 33])
    #expect(s.selection()?.kind == .sfx)
    s.send(Wire.gsReset + Wire.select(8, 3, 3))
    #expect(s.selection()?.map == .sc88Pro)
    #expect(s.selection()?.target?.bank == 8)
    s.send(Wire.gm + Wire.select(8, 3, 3))
    #expect(s.selection()?.map == .gm)
    #expect(s.selection()?.target?.bank == 0)
    s.send(Wire.xgOn + Wire.select(0, 64, 16))
    s.send(Wire.select(0, 119, 16)) // No such extension bank in this layout.
    #expect(s.selection()?.target?.bank == 64)
    #expect(s.selection()?.resolution == .fallback)
}

@Test func gsSharedAndIndependentRhythmGroups() throws {
    let s = try Synthesizer(soundFont: Wire.combined())
    s.send(Wire.gsReset + Wire.gs([0x40, 0x1a, 0x15, 1]) + [0xca, 25])
    for part: UInt8 in [9, 10] {
        #expect(s.selection(channel: part)?.target == .init(bank: 128, program: 25))
    }
    s.send(Wire.gs([0x40, 0x1b, 0x15, 2]) + [0xcb, 8])
    #expect(s.selection(channel: 11)?.target == .init(bank: 128, program: 8))
    #expect(s.selection(channel: 9)?.target?.program == 25)
    s.send(Wire.gs([0x41, 2, 38, 0]) + [0x9a, 38, 100])
    #expect(peak(s.render(frames: 512)) == 0)
    s.send([0x9b, 38, 100])
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send(Wire.gs([0x40, 0x1a, 0x15, 0]))
    #expect(s.selection(channel: 10)?.kind == .melodic)
}

@Test func noteOnOffSwitchesAndDrumSetupReset() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + Wire.xg([8, 0, 7, 2]))
    #expect(s.selection()?.kind == .drum)
    s.send(Wire.xg([0x30, 69, 10, 0]) + [0x90, 69, 127])
    #expect(s.activeVoices == 0)
    s.send(Wire.xg([0, 0, 0x7d, 0]) + Wire.xg([0x30, 69, 9, 0]) + [0x90, 69, 127])
    #expect(s.activeVoices == 1)
    _ = s.render(frames: 512)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 1)
    s.releaseNotes()
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 0)
    s.send(Wire.gsReset + Wire.gs([0x41, 8, 69, 0]) + [0x99, 69, 127])
    #expect(s.activeVoices == 0)
    s.send([0x99, 68, 127])
    #expect(s.activeVoices == 1)
}

@Test func drumNRPNSelectsOnlyTheRequestedKey() throws {
    for reset in [Wire.gsReset, Wire.xgOn] {
        let s = try Fixture.synth()
        s.send(reset + [0xb9, 99, 0x1a, 98, 38, 6, 0, 0x99, 38, 110])
        #expect(peak(s.render(frames: 1024)) == 0)
        s.send([0x99, 39, 110])
        #expect(peak(s.render(frames: 1024)) > 0.01)
        s.send(reset + [0xb9, 99, 0x18, 98, 69, 6, 76, 0x99, 69, 127])
        #expect(abs(frequency(s.render(frames: 4400)) - 880) < 2)
        s.send([0xb9, 99, 0x1a, 98, 69, 6, 0, 120, 0, 0x99, 69, 127])
        #expect(peak(s.render(frames: 1024)) == 0)
        s.send(reset + [0x99, 69, 127])
        #expect(peak(s.render(frames: 1024)) > 0.01)
    }
}

@Test func partAndMasterChangesReachTheSignalPath() throws {
    for gs in [true, false] {
        let s = try Fixture.synth()
        let reset = gs ? Wire.gsReset : Wire.xgOn
        func part(_ gsID: UInt8, _ xgID: UInt8, _ value: UInt8) -> [UInt8] {
            gs ? Wire.gs([0x40, 0x11, gsID, value]) : Wire.xg([8, 0, xgID, value])
        }
        s.send(reset + part(0x19, 0x0b, 0) + [0x90, 69, 110])
        #expect(peak(s.render(frames: 512)) == 0)
        s.send([0x91, 69, 110])
        #expect(peak(s.render(frames: 512)) > 0.01)
        s.send(gs ? Wire.gs([0x40, 0, 4, 0]) : Wire.xg([0, 0, 4, 0]))
        #expect(peak(s.render(frames: 2500)) == 0)
        // Isolate the part pan. Its default room send can reach the
        // opposite speaker as early as 12.7ms on XG.
        s.send(reset + part(0x1c, 0x0e, 127) + part(0x16, 8, 76) + [0xb0, 91, 0, 0x90, 69, 127])
        let panned = s.render(frames: 1000)
        #expect(peak(panned) < 0.0001)
        #expect(peak(panned, channel: 1) > 0.1)
        s.send(reset + part(0x16, 8, 76) + [0x90, 69, 127])
        #expect(abs(frequency(s.render(frames: 4400)) - 880) < 2)
        s.send(reset + part(0x02, 4, 2) + [0x90, 69, 127])
        #expect(s.activeVoices == 0)
        s.send([0x92, 69, 127])
        #expect(s.activeVoices == 2)
        s.send(part(0x02, 4, gs ? 16 : 127))
        _ = s.render(frames: 2048)
        #expect(s.activeVoices == 1)
    }
}

@Test func filteringAndNRPNDoNotLeakIntoRPN() throws {
    let s = try Fixture.synth()
    // Compare the same dry signal across GS and XG rooms.
    let note: [UInt8] = [0xb0, 91, 0, 0x90, 69, 127]
    func sound(_ command: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + command + note)
        return s.render(frames: 1000)
    }
    let regular = sound([])
    let filtered = sound([0xb0, 74, 0])
    #expect(filtered != regular)
    #expect(sound([0xb0, 99, 1, 98, 32, 6, 0]) == filtered)
    #expect(sound(Wire.xg([8, 0, 0x18, 0])) == filtered)
    #expect(sound(Wire.xg([8, 0, 0x37, 0]) + [0xb0, 99, 1, 98, 32, 6, 0]) == regular)
    s.send(Wire.gsReset + [0xb0, 99, 1, 98, 32, 6, 0] + note)
    #expect(s.render(frames: 1000) == filtered)
    s.send(Wire.gsReset + [0xb0, 101, 0, 100, 2, 6, 75, 96, 0, 99, 1, 98, 9, 6, 64] + note)
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 2)
}

@Test func editableXGDrumSetupsAreSharedAndPortSpecificByDefault() throws {
    let s = try Fixture.synth()
    let hit: [UInt8] = [0x99, 38, 127]
    s.send(Wire.xgOn + Wire.xg([0x30, 38, 2, 0]))
    s.send(hit)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send(hit, port: .b)
    #expect(peak(s.render(frames: 1024)) > 0.01)
    s.send(Wire.xgOn + Wire.xg([0x32, 38, 2, 0]))
    s.send(hit, port: .b)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send(Wire.xg([8, 1, 7, 4]) + [0x91, 38, 127]) // A2 joins B10's DrumS3.
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send(Wire.xg([0, 0, 0x7d, 2]) + [0x91, 38, 127])
    #expect(peak(s.render(frames: 1024)) > 0.01)
    s.send(Wire.xgOn + Wire.xg([0x31, 38, 2, 0]) + Wire.xg([8, 1, 7, 3]) + [0x91, 38, 127])
    #expect(peak(s.render(frames: 1024)) == 0) // Edit before the first assignment.
    s.send(Wire.xgOn + Wire.xg([8, 1, 7, 1]) + [0xb1, 99, 0x1a, 98, 38, 6, 0, 0x91, 38, 127])
    #expect(peak(s.render(frames: 1024)) > 0.01) // Basic DRUM is not editable.
}

@Test func xgVelocityLimitsAndRepeatedNotesRespectAssignment() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + Wire.xg([8, 0, 0x6d, 30]) + Wire.xg([8, 0, 0x6e, 100]))
    s.send([0x90, 60, 29, 61, 101])
    #expect(s.activeVoices == 0)
    s.send([0x90, 60, 30, 60, 100])
    _ = s.render(frames: 1500)
    #expect(s.activeVoices == 1)
    s.send(Wire.xg([8, 0, 6, 1]) + [0x90, 60, 90])
    _ = s.render(frames: 1500)
    #expect(s.activeVoices == 2)
    s.send(Wire.xgOn + Wire.xg([0x30, 60, 8, 1]) + [0x99, 60, 80, 60, 80])
    _ = s.render(frames: 1500)
    #expect(s.activeVoices == 2)
}
