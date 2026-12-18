// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func parameter(_ address: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.xg([8, 0, address, value])
}

private let note: [UInt8] = [0xb0, 91, 0, 0x90, 69, 120]

@Test func xgPartPitchRoutesTrackHeldKeysAndRemainEditableAfterRestore() throws {
    let s = try Fixture.synth()
    let cases: [(UInt8, [UInt8], [UInt8])] = [
        (0x1d, [0xb0, 1, 127], [0xb0, 1, 0]), (0x23, [0xe0, 127, 127], [0xe0, 0, 64]),
        (0x4d, [0xd0, 127], [0xd0, 0]), (0x53, [0xa0, 69, 127], [0xa0, 69, 0]),
        (0x5a, [0xb0, 16, 127], [0xb0, 16, 0]), (0x61, [0xb0, 17, 127], [0xb0, 17, 0])
    ]
    for (address, up, neutral) in cases {
        s.send(Wire.xgOn + parameter(0x20, 0) + parameter(address, 76) + note)
        #expect(abs(frequency(s.render(frames: 2000)) - 440) < 1)
        s.send(up)
        #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        s.send(note)
        #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
        s.send(neutral)
        #expect(abs(frequency(s.render(frames: 2000)) - 440) < 1)
    }
}

@Test func xgPolyPressureAddressesOneNoteAndCC121ResetsInputsOnly() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + parameter(0x55, 0) + note)
    s.send([0xa0, 70, 127])
    #expect(peak(s.render(frames: 256)) > 0.01)
    s.send([0xa0, 69, 127])
    #expect(peak(s.render(frames: 256)) == 0)
    s.send([0xb0, 121, 0])
    #expect(peak(s.render(frames: 256)) > 0.01)
    s.send([0xa0, 69, 127])
    #expect(peak(s.render(frames: 256)) == 0)
}

@Test func xgAssignableControllersCanReuseAnotherControllerOrBeReassigned() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + parameter(0x59, 5) + parameter(0x5a, 52) + note)
    s.send([0xb0, 5, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(parameter(0x59, 19))
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send([0xb0, 19, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(parameter(0x60, 20) + parameter(0x63, 0) + [0xb0, 20, 127])
    #expect(peak(s.render(frames: 256)) == 0)
    // A complete SysEx cancels the previous running status even when an
    // address is ignored. Compare states at equivalent stream boundaries.
    s.send(parameter(0x59, 19))
    let state = try s.snapshot()
    s.send(parameter(0x59, 96) + parameter(0x60, 127) + parameter(0x5a, 39) + parameter(0x61, 89))
    #expect(try s.snapshot() == state)
}

@Test func xgControllerDepthCanBeNeutralizedAndLFOChangesAreAudible() throws {
    let s = try Fixture.synth()
    func play(_ edits: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + edits + [0xb0, 1, 127, 16, 127, 0xd0, 127] + note)
        return s.render(frames: 16384)
    }
    let noVibrato = parameter(0x20, 0)
    let reference = play(noVibrato)
    #expect(!reference.elementsEqual(play([])))
    for field: UInt8 in [0x50, 0x51, 0x52, 0x5d, 0x5e, 0x5f] {
        let pcm = play(noVibrato + parameter(field, 120))
        #expect(pcm.allSatisfy { $0.isFinite })
        #expect(!pcm.elementsEqual(reference))
    }
    let muffled = play(noVibrato + parameter(0x5b, 0))
    #expect(peak(muffled) < 0.5 * peak(reference))
}
