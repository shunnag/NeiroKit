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

private func transient(_ rate: Int) throws -> Synthesizer {
    let data = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    return try Synthesizer(soundFont: Fixture.bank(data), sampleRate: rate)
}

@Test func xgDistortionDelayTapsAndFilteredFeedbackHaveIndependentTimes() throws {
    let s = try transient(44_000)
    for sub: UInt8 in [0, 1] {
        let taps = param(1, 100) + param(2, 200) + param(3, 300)
        let tone = param(5, 127) + param(8, 64) + param(9, 64)
        let program = Wire.xgOn + fx(0x5f, sub) + tone + taps
        s.send(program + param(4, 64) + note)
        let direct = s.render(frames: 150)
        #expect(peak(direct) > 0 && peak(direct) == peak(direct, channel: 1))
        #expect(peak(s.render(frames: 290)) == 0)
        let left = s.render(frames: 150)
        #expect(peak(left) == peak(direct) && peak(left, channel: 1) == 0)
        _ = s.render(frames: 290)
        let right = s.render(frames: 150)
        #expect(peak(right) == 0 && peak(right, channel: 1) == peak(direct))
        #expect(s.render(frames: 2000).allSatisfy { $0 == 0 })

        func repeatAt(_ level: Int) -> [Float] {
            s.send(program + param(4, level) + note)
            _ = s.render(frames: 1760)
            return s.render(frames: 150)
        }
        let positive = repeatAt(94)
        #expect(peak(positive) > 0.001 && peak(positive) < peak(direct))
        #expect(repeatAt(34).elementsEqual(positive.map { -$0 }))
    }
}

@Test func xgCompoundChainsKeepTheirPreDelayEditsAndRespectDryWet() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + note)
    let dry = s.render(frames: 4096)
    var patches: Set<[Float]> = []
    for type: UInt8 in [0x5f, 0x60, 0x61] {
        for low: UInt8 in [0, 1] {
            let setting = Wire.xgOn + fx(type, low) + param(1, 170) + param(type == 0x5f ? 5 : 3, 97)
            s.send(setting)
            let image = try s.snapshot()
            s.send(param(1, 14861) + param(1, 0) + param(10, 0))
            #expect(try s.snapshot() == image)
            s.send(note)
            let y = s.render(frames: 4096)
            #expect(y.allSatisfy { $0.isFinite } && peak(y) > 0.001)
            patches.insert(y)
            try s.restore(image)
            s.send(note)
            #expect([301, 811, 12, 1, 2971].flatMap { s.render(frames: $0) }.elementsEqual(y))
            s.send(setting + param(10, 1) + note)
            #expect(s.render(frames: 4096).elementsEqual(dry))
            s.send(setting + param(type == 0x5f ? 7 : 5, 0) + note)
            #expect(s.render(frames: 4096).allSatisfy { $0 == 0 })
            if type == 0x60 {
                s.send(setting + param(13, 79) + param(14, 7) + note)
                #expect(!s.render(frames: 4096).elementsEqual(y))
            } else if type == 0x61 {
                s.send(setting + param(12, 90) + note)
                #expect(!s.render(frames: 4096).elementsEqual(y))
            }
        }
    }
    #expect(patches.count == 6)
}

@Test func xgLongRepeatsCanOutlastTenSecondsButNotAProgramChange() throws {
    let s = try transient(8000)
    for type: UInt8 in [5, 0x5f, 0x60, 0x61] {
        var setup = Wire.xgOn + fx(type) + param(1, 14860)
        if type == 5 {
            setup += param(2, 14860) + param(4, 14860) + param(5, 122) + param(6, 0)
        } else if type == 0x5f {
            setup += param(2, 14860) + param(3, 14860) + param(4, 122)
        } else {
            setup += param(2, 122)
        }
        s.send(setup + note)
        _ = s.render(frames: 7 * 11_888)
        let late = s.render(frames: 300)
        #expect(peak(late) > 0.0001)
        s.send(fx(0x5f) + fx(type))
        #expect(s.render(frames: 12_000).allSatisfy { $0 == 0 })
    }
}

@Test func xgThruPassesSystemSendsWhileNoEffectMutesTheReturn() throws {
    let s = try Fixture.synth()
    let system = Wire.xg([2, 1, 0x5a, 1]) + Wire.xg([8, 0, 0x11, 0])
    func play(_ type: UInt8, _ low: UInt8 = 0, _ send: UInt8 = 127) throws -> [Float] {
        s.send(Wire.xgOn + fx(type, low) + system)
        let state = try s.snapshot()
        try s.restore(state)
        s.send([0xb0, 94, send] + note)
        return s.render(frames: 1500)
    }
    let through = try play(64)
    #expect(peak(through) > 0 && peak(through) == peak(through, channel: 1))
    #expect(try play(64, 0, 0).allSatisfy { $0 == 0 })
    for t: UInt8 in [0, 12, 15, 21, 63] {
        #expect(try play(t, 42).allSatisfy { $0 == 0 })
    }
    for t: UInt8 in [64, 0x4f, 0x59, 0x5b, 0x7f] {
        #expect(try play(t, 17).elementsEqual(through))
    }
}

@Test func xgUnsetSubtypesSelectTheBasicProgramInEachSlot() throws {
    let s = try Fixture.synth()
    for n: UInt8 in 0...2 {
        for t: UInt8 in [1, 5, 7, 0x14, 0x41, 0x48, 0x49, 0x4e, 0x52, 0x57, 0x60] {
            func saved(_ low: UInt8) throws -> Data {
                let select = n == 2 ? fx(t, low) : Wire.xg([3, n, 0, t, low]) + Wire.xg([3, n, 12, 0])
                s.send(Wire.xgOn + select)
                return try s.snapshot()
            }
            let base = try saved(0)
            #expect(try saved(127) == base)
            if t == 0x48 || t == 0x49 || t == 0x4e || t == 0x52 {
                let alternate = try saved(t == 0x48 ? 8 : 1)
                #expect((base == alternate) == (n != 2))
            }
        }
    }
}
