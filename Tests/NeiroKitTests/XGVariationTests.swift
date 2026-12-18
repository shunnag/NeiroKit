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

@Test func xgTalkModulationHasFiveDistinctVowelsAndMonoDrive() throws {
    let s = try Fixture.synth()
    func play(_ commands: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + fx(0x5d) + commands + note)
        return s.render(frames: 4096)
    }
    let vowels = (0...4).map { play(param(1, $0)) }
    #expect(Set(vowels).count == 5)
    for v in vowels {
        #expect(peak(v) > 0 && peak(v) == peak(v, channel: 1))
        #expect(v.allSatisfy { $0.isFinite })
    }
    #expect(play(param(1, 5) + param(2, 63)).elementsEqual(vowels[0]))
    #expect(play(param(4, 0)).allSatisfy { $0 == 0 })
    #expect(!play(param(3, 127)).elementsEqual(vowels[0]))
    #expect(play(param(1, 1) + param(2, 1)).elementsEqual(vowels[1]))
}

@Test func xgVowelEditsGlideFromTheSoundingFilterAndIgnoreRenderingBoundaries() throws {
    let s = try Fixture.synth()
    func change(_ speed: Int, _ sizes: [Int]) -> [Float] {
        s.send(Wire.xgOn + fx(0x5d) + param(2, speed) + note)
        _ = s.render(frames: 820)
        s.send(param(1, 1))
        return sizes.flatMap { s.render(frames: $0) }
    }
    let fast = change(62, [8000]), slow = change(1, [8000])
    #expect(!fast.elementsEqual(slow))
    #expect(change(62, [21, 1, 512, 786, 6680]).elementsEqual(fast))
    #expect(change(1, [21, 1, 512, 786, 6680]).elementsEqual(slow))
    s.send(Wire.xgOn + fx(0x5d) + param(1, 1) + note)
    _ = s.render(frames: 820)
    let target = s.render(frames: 8000)
    #expect(fast.suffix(900).elementsEqual(target.suffix(900)))
    #expect(!slow.suffix(900).elementsEqual(target.suffix(900)))
}

@Test func xgRotorDriveSetsMotionDepthAndAutoPanDistanceNeedsCircularMotion() throws {
    let s = try Fixture.synth()
    func play(_ settings: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + settings + note)
        return s.render(frames: 3400)
    }
    let still = fx(0x56) + param(2, 0) + param(3, 0)
    let dry = play(still)
    #expect(play(still + param(1, 100) + param(12, 60)).elementsEqual(dry))
    #expect(stride(from: 0, to: dry.count, by: 2).allSatisfy { dry[$0] == dry[$0 + 1] })
    for direction in 0...5 {
        let pan = fx(0x47) + param(4, direction)
        let equal = play(pan + param(3, 0)).elementsEqual(play(pan + param(3, 127)))
        #expect(equal == (direction != 3 && direction != 4))
    }
}
