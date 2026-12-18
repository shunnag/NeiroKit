// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let tone: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 120]
private let left: [UInt8] = [0xb0, 10, 0] + tone

private func effect(_ slot: Int, _ type: UInt8, _ part: UInt8 = 0) -> [UInt8] {
    if slot == 2 {
        return Wire.xg([2, 1, 0x40, type, 0]) + Wire.xg([2, 1, 0x5b, part])
    }
    return Wire.xg([3, UInt8(slot), 0, type, 0]) + Wire.xg([3, UInt8(slot), 12, part])
}

private func edit(_ slot: Int, _ number: Int, _ value: Int, wide: Bool = false) -> [UInt8] {
    if number >= 11 {
        return Wire.xg([slot == 2 ? 2 : 3, slot == 2 ? 1 : UInt8(slot),
                        UInt8((slot == 2 ? 0x70 : 0x20) + number - 11), UInt8(value)])
    }
    if slot != 2 && !wide { return Wire.xg([3, UInt8(slot), UInt8(1 + number), UInt8(value)]) }
    let address = UInt8((slot == 2 ? 0x40 : 0x2e) + 2 * number)
    return Wire.xg([slot == 2 ? 2 : 3, slot == 2 ? 1 : UInt8(slot), address, UInt8(value >> 7), UInt8(value & 127)])
}

private func burst() throws -> Synthesizer {
    try Fixture.synth(Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])]))
}

private func early(_ samples: [Float], from frame: Int = 0) -> Float {
    samples.dropFirst(2 * frame).prefix(200).map(abs).max() ?? 0
}

@Test func xgEqualizersRespectStereoAndShapeTheAssignedPart() throws {
    let s = try Fixture.synth()
    func play(_ program: [UInt8], _ performance: [UInt8] = left) -> [Float] {
        s.send(Wire.xgOn + program + performance)
        return s.render(frames: 2048)
    }
    let original = play([])
    #expect(peak(original) > 0.1 && peak(original, channel: 1) == 0)
    for i in 0...2 {
        let mono = effect(i, 0x4c)
        let centered = play(mono)
        #expect(abs(peak(centered) * 2 - peak(original)) < 1e-6)
        #expect(peak(centered) == peak(centered, channel: 1))
        #expect(play(mono + edit(i, 15, 1)).elementsEqual(original))
        let stereo = effect(i, 0x4d) + edit(i, 1, 40)
        let boosted = play(stereo + edit(i, 2, 76))
        let cut = play(stereo + edit(i, 2, 52))
        #expect(peak(boosted) > 3 * peak(original))
        #expect(early(cut, from: 500) < peak(original) * 0.35)
        #expect(peak(boosted, channel: 1) == 0)
        #expect(play(effect(i, 0x4c, 1)).elementsEqual(original))
        #expect(play(effect(i, 0x4c, 127)).elementsEqual(original))
    }
}

@Test func xgPartNumbersUseReceiverMappingIncludingPortBAndTopBit() throws {
    let s = try Fixture.synth()
    let incoming = Wire.xg([8, 31, 4, 17]) + Wire.xg([8, 17, 4, 127])
    s.send(Wire.xgOn + incoming + effect(0, 0x4c, 31))
    s.send([0xb1, 10, 0, 91, 0, 0x91, 69, 127], port: .b)
    let b = s.render(frames: 128)
    #expect(peak(b) > 0.01 && peak(b) == peak(b, channel: 1))
    s.send(Wire.xgOn + effect(1, 0x4c, 16) + left)
    #expect(peak(s.render(frames: 128), channel: 1) == 0)
}

@Test func xgGuitarProgramsHaveIndependentDriveLevelAndDryPath() throws {
    let s = try Fixture.synth()
    func play(_ config: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + config + left)
        return s.render(frames: 1024)
    }
    let clean = play([])
    for id: UInt8 in [0x49, 0x4a, 0x4b] {
        for i in 0...2 {
            let program = effect(i, id)
            let wet = play(program)
            #expect(peak(wet) > 0.01 && peak(wet) == peak(wet, channel: 1))
            #expect(play(program + edit(i, 10, 1)).elementsEqual(clean))
            #expect(peak(play(program + edit(i, id == 0x4b ? 4 : 5, 0))) == 0)
            #expect(!play(program + edit(i, 1, 120)).elementsEqual(wet))
            #expect(!play(program + edit(i, 11, 0)).elementsEqual(wet))
        }
    }
}

@Test func xgInsertionDelayUsesWideAddressesAndKeepsThreeIndependentHistories() throws {
    let s = try burst()
    var setup = Wire.xgOn
    for i in 0...2 {
        let n = (i + 1) * 100
        setup += effect(i, 6, UInt8(i))
        for (p, v) in [(1, n), (2, n), (5, 64), (10, 127)] { setup += edit(i, p, v, wide: true) }
        if i != 2 {
            setup += edit(i, 1, 10) + edit(i, 10, 1)
            setup += Wire.xg([3, UInt8(i), 0x31, 0, 20])
        }
    }
    s.send(setup + tone + [0xb1, 91, 0, 0x91, 69, 120, 0xb2, 91, 0, 0x92, 69, 120])
    let output = s.render(frames: 2000)
    #expect(early(output) == 0)
    for i in 1...3 {
        #expect(early(output, from: i * 440 - 140) == 0)
        #expect(early(output, from: i * 440) > 0.01)
    }
}

@Test func xgTwoInsertsThenVariationRunInSeriesBeforePartSends() throws {
    let s = try burst()
    var chain = Wire.xgOn
    for i in 0...2 {
        chain += effect(i, 6)
        for (p, v) in [(1, 100), (2, 100), (5, 64), (10, 127)] { chain += edit(i, p, v, wide: true) }
    }
    // Three 10 ms delays on the same part. There must be no parallel copies.
    s.send(chain + tone)
    #expect(peak(s.render(frames: 1320)) == 0)
    #expect(peak(s.render(frames: 100)) > 0.001)
    let wetOnly = Wire.xg([8, 0, 0x11, 0]) + Wire.xg([2, 1, 0x5a, 1])
    s.send(chain + wetOnly + [0xb0, 91, 0, 94, 127, 0x90, 69, 120])
    #expect(peak(s.render(frames: 1320)) == 0)
    #expect(peak(s.render(frames: 100)) > 0.001)
}

@Test func xgMaximumDelayTimesDoNotAliasAtRingWrap() throws {
    let s = try burst()
    for i in [0, 2] {
        for type: UInt8 in [5, 6, 7, 8] {
            let maxTime = i == 2 ? (type < 7 ? 14860 : 7430) : (type < 7 ? 7429 : 3714)
            var setup = Wire.xgOn + effect(i, type)
            for (id, v) in [(1, maxTime), (type == 7 ? 3 : 2, maxTime), (10, 127)] {
                setup += edit(i, id, v, wide: true)
            }
            if type == 5 { setup += edit(i, 6, 0, wide: true) }
            if type == 7 { setup += edit(i, 8, 0, wide: true) }
            s.send(setup)
            let saved = try s.snapshot()
            s.send(edit(i, 1, maxTime + 1, wide: true))
            #expect(try s.snapshot() == saved)
            try s.restore(saved)
            s.send(tone)
            let silence = s.render(frames: (maxTime * 44) / 10)
            #expect(silence.allSatisfy { $0 == 0 })
            #expect(early(s.render(frames: 110)) > 0.01)
        }
    }
}

@Test func xgSystemReturnHonorsPanAndIgnoresLocalDryWet() throws {
    let s = try Fixture.synth()
    let config = Wire.xgOn + effect(2, 0x49) + Wire.xg([2, 1, 0x5a, 1])
        + Wire.xg([2, 1, 0x57, 127]) + Wire.xg([8, 0, 0x11, 0])
    func apply(_ edits: [UInt8], _ send: UInt8 = 127) -> [Float] {
        s.send(config + edits + [0xb0, 94, send] + tone)
        return s.render(frames: 1024)
    }
    let wet = apply([])
    #expect(peak(wet) == 0 && peak(wet, channel: 1) > 0.01)
    #expect(wet.elementsEqual(apply(edit(2, 10, 1))))
    #expect(peak(apply([], 0), channel: 1) == 0)
    #expect(peak(apply(Wire.xg([2, 1, 0x56, 0])), channel: 1) == 0)
}

@Test func xgInsertsAndDelayShelvesSurviveSaveLoadAndSplitRendering() throws {
    let bank = try Fixture.bank()
    var command = Wire.xgOn + effect(0, 0x49) + edit(0, 1, 120)
    command += effect(1, 0x4b) + edit(1, 2, 2) + edit(1, 3, 34)
    command += effect(2, 6) + edit(2, 1, 9) + edit(2, 2, 7) + edit(2, 13, 37)
    command += edit(2, 14, 76) + edit(2, 15, 30) + edit(2, 16, 52)
    for rate in [8000, 44100, 96000, 384000] {
        let a = try Synthesizer(soundFont: bank, sampleRate: rate)
        let b = try Synthesizer(soundFont: bank, sampleRate: rate)
        a.send(command)
        let saved = try a.snapshot()
        try b.restore(saved)
        #expect(try b.snapshot() == saved)
        a.send(tone)
        b.send(tone)
        let full = a.render(frames: 4096)
        let split = [17, 1, 62, 127, 3, 911, 2975].flatMap { b.render(frames: $0) }
        #expect(full.elementsEqual(split))
        #expect(full.allSatisfy { $0.isFinite && abs($0) < 10 } && peak(full) > 0.001)
        a.send(Wire.gsReset)
        #expect(a.render(frames: 512).allSatisfy { $0 == 0 })
    }
}

@Test func xgInsertInvalidAddressesAndLiteProfilesLeaveTheStateAlone() throws {
    let bank = try Fixture.bank()
    for profile: MIDIProfile in [.xgLite, .xgLiteExtended, .gm, .sc88Pro] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        let saved = try s.snapshot()
        s.send(effect(0, 0x4b) + effect(1, 0x49) + effect(2, 0x4c))
        #expect(try s.snapshot() == saved)
    }
    let s = try Fixture.synth()
    s.send(Wire.xgOn + effect(0, 0x4b) + effect(1, 0x4c) + effect(2, 0x4d))
    let saved = try s.snapshot()
    s.send(Wire.xg([3, 0, 0, 0x49]) + Wire.xg([3, 0, 12, 32]) + Wire.xg([3, 2, 0, 0x49, 0]))
    s.send(edit(0, 1, 80, wide: true) + edit(0, 2, 4) + edit(0, 10, 0))
    s.send(edit(1, 1, 51) + edit(1, 2, 55) + edit(1, 4, 9) + edit(1, 15, 2))
    s.send(edit(2, 3, 59) + edit(2, 4, 77) + edit(2, 2, 140))
    #expect(try s.snapshot() == saved)
}
