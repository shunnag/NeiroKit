// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func patch(_ type: Int, edits: [(UInt8, UInt8)] = []) -> [UInt8] {
    var s = Wire.gs([0x40, 0x41, 0x22, 1])
    s += Wire.gs([0x40, 3, 0, UInt8(type >> 8), UInt8(type & 127)])
    s += set(0x17, 0)
    for (address, value) in edits { s += set(address, value) }
    return s
}

private func set(_ address: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.gs([0x40, 3, address, value])
}

private let note: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 121]
private let flat: [(UInt8, UInt8)] = [(4,64), (6,64), (9,64), (12,64)]

private func instrument(_ rate: Int = 44000, _ cycles: Int = 1) throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(cycles: cycles))
    return try Synthesizer(soundFont: bank, sampleRate: rate, configuration: .init(profile: .sc88Pro))
}

private func play(_ s: Synthesizer, _ data: [UInt8], _ frames: Int = 4400) -> [Float] {
    s.reset()
    s.send(data + note)
    return s.render(frames: frames)
}

@Test func gsInsertStereoEQPreservesLeftAndRightAndSelectsFourBands() throws {
    let s = try instrument()
    let eq = patch(0x100, edits: flat)
    let dry = play(s, [])
    #expect(dry == play(s, eq))
    let left = play(s, eq + [0xb0, 10, 0])
    #expect(peak(left) > 0 && peak(left, channel: 1) < 0.00001)
    for address: UInt8 in [4, 6, 9, 12] {
        let edit = set(7, 24) + set(10, 24) + set(address, 76)
        #expect(play(s, eq + edit) != dry)
    }
    let cut = play(s, eq + set(7, 24) + set(9, 52))
    let boost = play(s, eq + set(7, 24) + set(9, 76))
    #expect(peak(cut) < 0.7 * peak(dry))
    #expect(peak(boost) > 2.5 * peak(dry))
}

@Test func gsInsertMonoProgramsIgnorePartAndMasterPanButKeepTheirOwn() throws {
    let s = try instrument()
    let pan = Wire.gs([0x40, 0, 6, 127]) + [0xb0, 10, 0]
    for type in [0x101, 0x103, 0x110, 0x111] {
        let s1 = patch(type)
        let centered = play(s, s1)
        #expect(peak(centered) > 0)
        #expect(play(s, s1 + pan) == centered)
        let left = play(s, s1 + pan + set(0x15, 1))
        #expect(peak(left) > 0 && peak(left, channel: 1) == 0)
        let right = play(s, s1 + pan + set(0x15, 127))
        #expect(peak(right) == 0 && peak(right, channel: 1) > 0)
        let boost = Wire.gs([0x40, 2, 1, 76])
        let wet = play(s, s1 + pan + boost)
        #expect(wet != centered)
        #expect(play(s, s1 + pan + boost + set(0x1f,0)) == centered)
    }
}

@Test func gsInsertControlSourcesAreRelativeAndOnlyAssignedPartsCanMoveThem() throws {
    let s = try instrument()
    let eq = patch(0x100, edits: flat + [(0x16, 0), (0x1b, 16), (0x1c, 127)])
    let dry = play(s, [])
    #expect(peak(play(s, eq + [0xb1, 16, 127])) == 0)
    #expect(play(s, eq + [0xb0, 16, 127]) == dry)
    let expected = play(s, eq + set(0x16,64))
    #expect(play(s, eq + [0xb0,16,127,16,64]) == expected)
    // Channel pressure can also modulate the SF2 voice. Use the same
    // pressure in the fixed-level comparison and isolate the EFX route.
    let pressure = play(s, eq + set(0x16,64) + [0xd0,64])
    #expect(play(s, eq + set(0x1b,0x60) + [0xd0,64]).elementsEqual(pressure))
    #expect(peak(play(s, eq + set(0x1b,0x61) + [0xe0,0,64])) == 0)
    let inverted = set(0x16,127) + set(0x1c,0)
    #expect(peak(play(s, eq + inverted + [0xb0,16,127])) == 0)
    let gate = patch(0x156, edits: [(0x1d, 17), (0x1e, 0), (0x16,127)])
    #expect(peak(play(s, gate + [0xb0,17,127])) == 0)
    #expect(peak(play(s, gate + [0xb0,17,127,121,0])) > 0)
}

@Test func gsInsertToneProgramsRecallControllersAndRejectInvalidAddresses() throws {
    let s = try instrument()
    let restore = try instrument()
    for type in [0x100,0x101,0x102,0x103,0x110,0x111,0x156] {
        let setup = patch(type, edits: [(0x1b,16), (0x1c,35), (0x1d,17), (0x1e,104)])
        s.reset()
        // End running status before comparing with another complete SysEx.
        s.send(setup + [0xb0,16,80,17,96] + set(0x17,0))
        let state = try s.snapshot()
        s.send(set(2,1) + set(0x1b,98) + set(0x1f,2))
        #expect(try s.snapshot() == state)
        s.send(note)
        let whole = s.render(frames: 4200)
        #expect(whole.allSatisfy { $0.isFinite })
        #expect(peak(whole) + peak(whole, channel: 1) > 0)
        _ = restore.render(frames: 843)
        try restore.restore(state)
        #expect(try restore.snapshot() == state)
        restore.send(note)
        var split: [Float] = []
        for size in [1,63,500,37,3599] { split += restore.render(frames: size) }
        #expect(split.elementsEqual(whole), "GS type \(type)")
    }
}

@Test func gsInsertDriveAndEnhancerListenToTheirIndividualFields() throws {
    let s = try instrument(48000, 5)
    let enhancer = patch(0x102, edits: [(0x13,64), (4,0)])
    #expect(play(s, enhancer).elementsEqual(play(s, [])))
    #expect(!play(s, enhancer + set(4,127)).elementsEqual(play(s, [])))
    for type in [0x110,0x111] {
        let amp = patch(type)
        let direct = play(s, amp + set(5,0))
        let quieter = play(s, amp + set(5,0) + set(3,1))
        #expect(!quieter.elementsEqual(direct))
        var previous = direct
        for cabinet: UInt8 in 0...3 {
            let wet = play(s, amp + set(4,cabinet))
            #expect(!wet.elementsEqual(previous))
            previous = wet
        }
    }
}
