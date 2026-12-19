// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func module(_ profile: MIDIProfile, device: UInt8 = 0) throws -> Synthesizer {
    let s = try Fixture.synth()
    try s.configure(.init(profile: profile, deviceNumber: device))
    return s
}

private func volume(_ msb: UInt8, _ lsb: UInt8, id: UInt8 = 0x7f) -> [UInt8] {
    [0xf0, 0x7f, id, 4, 1, lsb, msb, 0xf7]
}

private func reference(_ msb: UInt8, _ lsb: UInt8 = 0, id: UInt8 = 0x10) -> [UInt8] {
    [0xf0, 0x43, id, 0x27, 0x30, 0, 0, msb, lsb, 97, 0xf7]
}

private let note: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 106]

@Test func masterLevelUsesTheSevenBitHardwareRegister() throws {
    for p in [MIDIProfile.xg, .xgLite, .xgLiteExtended, .sc55Map, .sc88, .sc88Pro] {
        let a = try module(p), b = try module(p)
        for msb: UInt8 in [127, 64, 1, 0] {
            a.send(volume(msb, 17))
            switch p {
            case .xg: b.send(Wire.xg([0, 0, 4, msb]))
            case .xgLite, .xgLiteExtended: b.send(volume(msb, 0))
            default: b.send(Wire.gs([0x40, 0, 4, msb]))
            }
            #expect(try a.snapshot() == b.snapshot())
            if msb == 127 { a.send(note); b.send(note) }
            let pcm = a.render(frames: 560)
            #expect(pcm.elementsEqual(b.render(frames: 560)))
            #expect((peak(pcm) == 0) == (msb == 0))
        }
        a.send(volume(127, 0))
        #expect(peak(a.render(frames: 560)) > 0)
    }
    for p in [MIDIProfile.gm, .automatic] {
        let s = try module(p)
        s.send(volume(0, 17) + note)
        #expect(peak(s.render(frames: 560)) > 0)
        s.send(volume(0, 0))
        #expect(peak(s.render(frames: 560)) == 0)
    }
}

@Test func masterLevelInDoubleModeIsIndependent() throws {
    let s = try module(.sc88Pro)
    s.send(Wire.gs([0, 0, 127, 1]))
    s.send(volume(0, 127), port: .b)
    s.send(note, port: .b)
    #expect(peak(s.render(frames: 560)) == 0)
    s.send(note)
    #expect(peak(s.render(frames: 560)) > 0)
    s.send(volume(0, 11))
    #expect(peak(s.render(frames: 560)) == 0)
    s.send(volume(127, 0), port: .b)
    #expect(peak(s.render(frames: 560)) > 0)
}

@Test func xgUniversalReceiverUsesJustTheDeviceNibble() throws {
    let s = try module(.xg, device: 5)
    let initial = try s.snapshot()
    s.send(note + volume(0, 0, id: 0x64))
    #expect(peak(s.render(frames: 560)) > 0)
    s.send(volume(0, 17, id: 0x65))
    #expect(peak(s.render(frames: 560)) == 0)
    s.send([0xf0, 0x7e, 0x04, 9, 1, 0xf7])
    #expect(s.activeVoices == 1)
    s.send([0xf0, 0x7e, 0x05, 9, 1, 0xf7])
    #expect(s.activeVoices == 0)
    #expect(try initial == s.snapshot())
    s.send(Wire.xg([0, 0, 4, 0], id: 0x65))
    #expect(try initial == s.snapshot())
    for p in [MIDIProfile.gm, .sc88Pro, .xgLite] {
        let other = try module(p, device: 5)
        other.send(note + volume(0, 0, id: 0x65))
        #expect(peak(other.render(frames: 560)) > 0)
    }
}

@Test func xgResetRestoresMidiTuningAfterSongTuningAndSnapshot() throws {
    // Model 27 sets +50 cents. Model 4C temporarily selects -50.
    let temporary = Wire.xg([0, 0, 0, 0, 2, 0, 12])
    for reset in [Wire.xgOn, Wire.gm] {
        let a = try module(.xg), b = try module(.xg)
        // A reset arriving on B must not disrupt running status on A.
        a.send(reference(12) + [0x90])
        let expected = try a.snapshot()
        a.send(temporary + note)
        #expect(abs(frequency(a.render(frames: 8800)) - 440 * exp2(-50.0 / 1200)) < 1)
        let state = try a.snapshot()
        try b.restore(state)
        #expect(try b.snapshot() == state)
        for s in [a, b] {
            s.send(reset, port: .b)
            #expect(s.activeVoices == 0)
            #expect(s.selection()?.map == .xg)
            #expect(try s.snapshot() == expected)
            s.send([69, 106])
            #expect(s.activeVoices == 1)
            #expect(abs(frequency(s.render(frames: 8800)) - 440 * exp2(50.0 / 1200)) < 1)
            s.send(Wire.xg([0, 0, 0x7f, 0]) + reset + note)
            #expect(abs(frequency(s.render(frames: 8800)) - 440) < 1)
        }
    }
}

@Test func xgReferenceIsAddressedAndClearsOnExplicitReset() throws {
    let s = try module(.xg)
    let initial = try s.snapshot()
    s.send(reference(12, id: 0x11) + reference(16) + reference(7, 16))
    #expect(try s.snapshot() == initial)
    for pitch: (UInt8, UInt8) in [(0, 0), (15, 15), (3, 7)] {
        s.send(reference(pitch.0, pitch.1))
        let changed = try s.snapshot()
        try s.restore(changed)
        s.send(Wire.xgOn)
        #expect(try s.snapshot() == changed)
    }
    s.send(reference(8))
    #expect(try s.snapshot() == initial)
    s.send(Wire.xg([0, 0, 0, 0, 3, 1, 0]) + Wire.xgOn)
    #expect(try s.snapshot() == initial)
    s.send(reference(2))
    s.reset()
    #expect(try s.snapshot() == initial)
    s.send(reference(12) + Wire.gsReset + Wire.xgOn)
    #expect(try s.snapshot() == initial)
}

@Test func xgModeSelectionRemainsAutomaticForMixedSongLists() throws {
    let s = try module(.automatic)
    s.send(Wire.xgOn + reference(12) + Wire.gm)
    #expect(s.selection()?.map == .gm)
    s.send(note)
    #expect(abs(frequency(s.render(frames: 8800)) - 440) < 1)
    s.send(Wire.xgOn + note)
    #expect(abs(frequency(s.render(frames: 8800)) - 440) < 1)
}
