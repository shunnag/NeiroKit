// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func fx(_ msb: UInt8, _ lsb: UInt8 = 0) -> [UInt8] {
    Wire.xg([2, 1, 64, msb, lsb]) + Wire.xg([2, 1, 0x5b, 0])
}

private func param(_ id: UInt8, _ value: Int) -> [UInt8] {
    if id > 10 { return Wire.xg([2, 1, 0x70 + (id - 11), UInt8(value)]) }
    return Wire.xg([2, 1, 64 + id * 2, UInt8(value >> 7), UInt8(value & 127)])
}

private let note: [UInt8] = [0xb0, 91, 0, 93, 0, 10, 0, 0x90, 69, 124]

@Test func xgTwoWayRotorHasIndependentBandsAndDirectionalMics() throws {
    let s = try Fixture.synth()
    func play(_ edits: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + fx(0x56) + edits + note)
        return s.render(frames: 4200)
    }
    let mono = play(param(12, 0))
    #expect(peak(mono) > 0.01 && stride(from: 0, to: mono.count, by: 2).allSatisfy { mono[$0] == mono[$0 + 1] })
    let stereo = play(param(12, 60))
    #expect(stride(from: 0, to: stereo.count, by: 2).contains { stereo[$0] != stereo[$0 + 1] })
    let bass = param(4, 1), horn = param(4, 127)
    let low = play(bass), high = play(horn)
    #expect(peak(low) > 0 && peak(high) > 0 && !low.elementsEqual(high))
    #expect(play(horn + param(2, 127) + param(7, 76)).elementsEqual(high))
    #expect(play(bass + param(3, 127) + param(9, 52)).elementsEqual(low))
    #expect(!play(horn + param(3, 127)).elementsEqual(high))
    #expect(!play(bass + param(2, 127)).elementsEqual(low))
    #expect(peak(play(bass + param(11, 14))) < peak(play(bass + param(11, 54))))
    #expect(play(param(12, 61) + param(11, 55) + param(4, 0)).elementsEqual(play([])))
}

@Test func xgRotorControllerIsRelativeToTheStoredSpeed() throws {
    let s = try Fixture.synth()
    let selection = Wire.xgOn + fx(0x56)
    s.send(selection + Wire.xg([2, 1, 0x5c, 108]))
    let image = try s.snapshot()
    try s.restore(image)
    s.send([0xb0, 1, 127] + note)
    let actual = [47, 12, 960, 67, 3200].flatMap { s.render(frames: $0) }
    s.send(selection + param(1, 60) + [0xb0, 1, 127] + note)
    #expect(actual.elementsEqual(s.render(frames: 4286)))
    s.send(selection + [0xb0, 1, 127] + note)
    #expect(!actual.elementsEqual(s.render(frames: 4286)))
}
