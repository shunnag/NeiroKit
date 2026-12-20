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
        // Neutralize the tone contour to isolate the input-mode switch.
        let mono = effect(i, 0x4c) + edit(i, 1, 64) + edit(i, 3, 64) + edit(i, 5, 64)
        let centered = play(mono)
        #expect(abs(peak(centered) * 2 - peak(original)) < 1e-6)
        #expect(peak(centered) == peak(centered, channel: 1))
        #expect(play(mono + edit(i, 15, 1)).elementsEqual(original))
        let stereo = effect(i, 0x4d) + edit(i, 1, 40) + edit(i, 4, 64)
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

@Test func xgDynamicsUseTimeConstantsAndSeparateGateThresholds() throws {
    let s = try Fixture.synth()
    func run(_ effect: [UInt8], _ velocity: UInt8 = 127) -> [Float] {
        s.send(Wire.xgOn + effect + [0xb0, 10, 0, 91, 0, 0x90, 69, velocity])
        return s.render(frames: 4096)
    }
    // 1 ms attack, 10 ms release, -22 dB threshold and a 20:1 ratio.
    var setup = effect(0, 0x53)
    for (id, v) in [(1, 0), (2, 0), (3, 105), (4, 7), (5, 127)] { setup += edit(0, id, v) }
    let fast = run(setup)
    let slow = run(setup + edit(0, 1, 19))
    let bypass = run(setup + edit(0, 4, 0))
    #expect(peak(fast) == peak(fast, channel: 1))
    #expect(early(fast, from: 3000) < 0.8 * early(bypass, from: 3000))
    #expect(early(slow, from: 200) > early(fast, from: 200))
    let stereo = run(effect(2, 0x53))
    #expect(peak(stereo) > 0.01 && peak(stereo, channel: 1) == 0)
    let gate = effect(2, 0x54) + edit(2, 3, 97)
    #expect(peak(run([], 18)) > 0 && peak(run(gate, 18)) == 0)
    #expect(peak(run(gate)) > 0.1)
    #expect(peak(run(gate + edit(2, 4, 0))) == 0)
}

@Test func xgExciterVoiceCancelAndCompressorDistortionRespectBlockAvailability() throws {
    let s = try Fixture.synth()
    func play(_ config: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + config + tone)
        return s.render(frames: 4096)
    }
    let original = play([])
    #expect(play(effect(1, 0x55)).elementsEqual(original))
    #expect(early(play(effect(2, 0x55)), from: 1000) < early(original, from: 1000))
    let exciter = effect(0, 0x51)
    #expect(play(exciter + edit(0, 3, 0)).elementsEqual(original))
    #expect(!play(exciter).elementsEqual(original))
    let compound = Wire.xg([2, 1, 0x40, 0x49, 1]) + Wire.xg([2, 1, 0x5b, 0])
    let full = play(compound)
    #expect(peak(full) > 0.01)
    #expect(!play(compound + edit(2, 14, 80)).elementsEqual(full))
    let saved = try s.snapshot()
    try s.restore(saved)
    #expect(try s.snapshot() == saved)
}

@Test func xgAutoPanUsesThePublishedFrequencyAndAdvancesThroughRests() throws {
    let s = try Fixture.synth()
    var setup = Wire.xgOn + effect(0, 0x47)
    // 53 maps to 2.23 Hz. Its first quarter is 4933 frames at 44 kHz.
    for (parameter, value) in [(1, 53), (2, 70), (3, 23), (4, 0)] { setup += edit(0, parameter, value) }
    func after(rests: [Int]) -> [Float] {
        s.send(setup)
        for n in rests { _ = s.render(frames: n) }
        s.send(tone)
        return s.render(frames: 100)
    }
    let quarter = after(rests: [4933])
    #expect(quarter.elementsEqual(after(rests: [1, 31, 67, 192, 4642])))
    let later = after(rests: [14798])
    let ratio = sqrt(Float(127 + 70) / Float(127 - 70))
    #expect(abs(peak(quarter, channel: 1) / peak(quarter) - ratio) < 0.003)
    #expect(abs(peak(later) / peak(later, channel: 1) - ratio) < 0.003)
}

@Test func xgMovingEffectsUseIndependentPhaseAndRemainBoundedAtExtremeSettings() throws {
    let bank = try Fixture.bank()
    for rate in [8000, 48000, 384000] {
        let s = try Synthesizer(soundFont: bank, sampleRate: rate)
        for type: UInt8 in [0x45, 0x46, 0x47, 0x48, 0x4e] {
            var setup = Wire.xgOn + effect(2, type) + edit(2, 1, 127) + edit(2, 2, 127)
            if type != 0x45 { setup += edit(2, 3, 127) }
            if type == 0x48 { setup += edit(2, 11, 12) + edit(2, 4, 127) + edit(2, 12, 1) }
            if type == 0x4e { setup += edit(2, 4, 120) }
            if type == 0x46 { setup += edit(2, 14, 124) }
            s.send(setup + tone)
            let a = s.render(frames: 16384)
            s.send(setup + tone)
            let b = [64, 1, 16, 3, 791, 132, 15377].flatMap { s.render(frames: $0) }
            #expect(a.elementsEqual(b))
            #expect(peak(a) > 0.0001 && a.allSatisfy { $0.isFinite && abs($0) < 20 })
        }
    }
}

@Test func xgChorusDelayUsesProgramUnitsAndDryWetIsIndependent() throws {
    let s = try burst()
    for slot in 0...2 {
        for type: UInt8 in [0x41, 0x42, 0x43, 0x44] {
            var setup = Wire.xgOn + effect(slot, type) + edit(slot, 2, 0)
                + edit(slot, type == 0x44 ? 3 : 4, 100)
            // Celeste has a 4 dB mid boost before the dry/wet split.
            // Its IIR tail is independent of the delayed signal.
            if type == 0x42 && slot == 2 { setup += edit(slot, 12, 64) }
            s.send(setup + edit(slot, 10, 127) + tone)
            #expect(peak(s.render(frames: 440)) == 0)
            #expect(peak(s.render(frames: 120)) > 0.01)
            s.send(setup + edit(slot, 10, 1) + tone)
            #expect(peak(s.render(frames: 120)) > 0.01)
            #expect(peak(s.render(frames: 600)) == 0)
        }
    }
}

@Test func xgAlternateChorusPresetsAndAmbienceHaveSeparateStereoTaps() throws {
    let s = try Fixture.synth()
    func play(_ program: [UInt8]) throws -> [Float] {
        s.send(Wire.xgOn + program + Wire.xg([2, 1, 0x5b, 0]) + edit(2, 10, 127))
        let saved = try s.snapshot()
        try s.restore(saved)
        s.send(tone)
        return s.render(frames: 4096)
    }
    for type: UInt8 in [0x41, 0x42, 0x43, 0x48] {
        let a = try play(Wire.xg([2, 1, 0x40, type, 0]))
        let b = try play(Wire.xg([2, 1, 0x40, type, 8]))
        #expect(peak(a) > 0 && peak(b) > 0 && !a.elementsEqual(b))
    }
    let ambience = try play(effect(2, 0x58) + edit(2, 1, 40) + edit(2, 2, 1))
    #expect(peak(ambience) > 0 && ambience.prefix(2 * 176).allSatisfy { $0 == 0 })
    #expect(stride(from: 0, to: ambience.count, by: 2).allSatisfy { ambience[$0] == -ambience[$0 + 1] })
}

@Test func xgPitchChangeAndDetuneUseTheSamplingClock() throws {
    let s = try Fixture.synth()
    for delta in [-12, 12] {
        var cmd = Wire.xgOn + effect(2, 0x50)
        for (id, v) in [(1, delta + 64), (3, 64), (4, 64), (10, 127)] { cmd += edit(2, id, v) }
        s.send(cmd + tone)
        _ = s.render(frames: 4000)
        let pcm = s.render(frames: 22000)
        #expect(abs(frequency(pcm) - (delta < 0 ? 220 : 880)) < 15)
    }
    s.send(Wire.xgOn + effect(0, 0x57) + edit(0, 1, 114) + edit(0, 10, 127) + tone)
    _ = s.render(frames: 4000)
    let output = s.render(frames: 22000)
    #expect(frequency(output) > 448 && frequency(Array(output.dropFirst())) < 432)
}

@Test func xgEffectDefaultsMatchExplicitParameterMessages() throws {
    let s = try Fixture.synth()
    let choices: [(UInt8, [Int])] = [
        (5, [3333, 1667, 5000, 5000, 74, 100, 10, 0, 0, 32]),
        (6, [2500, 3750, 3752, 3750, 87, 10, 0, 0, 0, 32]),
        (7, [1700, 80, 1780, 80, 10, 1700, 1780, 0, 0, 40]),
        (8, [1700, 1750, 111, 1, 10, 0, 0, 0, 0, 32]),
        (0x4c, [70, 34, 60, 10, 70, 28, 46])
    ]
    for (type, defaults) in choices {
        let setup = Wire.xgOn + effect(2, type)
        s.send(setup)
        let before = try s.snapshot()
        for (i, value) in defaults.enumerated() { s.send(edit(2, i + 1, value)) }
        #expect(try s.snapshot() == before)
    }
}

@Test func xgEffectControlDepthModulatesFromTheBaseValueOnAllSlots() throws {
    let s = try Fixture.synth()
    let setup = Wire.xgOn + Wire.xg([8, 0, 0x20, 0]) + Wire.xg([8, 0, 0x23, 64])
        + Wire.xg([8, 0, 0x59, 18]) + Wire.xg([8, 0, 0x60, 19])
    let sources: [[UInt8]] = [[0xb0, 1, 127], [0xe0, 127, 127], [0xd0, 127], [0xb0, 18, 127], [0xb0, 19, 127]]
    for i in 0...2 {
        let program = setup + effect(i, 0x49) + edit(i, 1, 37)
        func play(_ command: [UInt8]) -> [Float] {
            s.send(program + command + tone)
            return s.render(frames: 512)
        }
        let base = play([]), raised = play(edit(i, 1, 100))
        #expect(!base.elementsEqual(raised))
        for (index, cc) in sources.enumerated() {
            let depth = i == 2 ? Wire.xg([2, 1, UInt8(0x5c + index), 127])
                               : Wire.xg([3, UInt8(i), UInt8(13 + index), 127])
            let controlled = play(depth + cc)
            #expect(controlled.elementsEqual(raised))
            #expect(play(depth + cc + [0xb0, 121, 0]).elementsEqual(base))
        }
    }
}

@Test func xgControllerKeepsDelayHistoryAndDoesNotPersistItsOffset() throws {
    let s = try burst()
    for slot in 0...2 {
        let depth = slot == 2 ? Wire.xg([2, 1, 0x5f, 127]) : Wire.xg([3, UInt8(slot), 16, 127])
        let patch = Wire.xgOn + effect(slot, 6) + edit(slot, 1, 100, wide: true)
            + edit(slot, 2, 100, wide: true) + edit(slot, 10, 1, wide: true) + depth
        s.send(patch + tone)
        #expect(peak(s.render(frames: 100)) > 0.01)
        s.send([0xb0, 16, 127])
        #expect(peak(s.render(frames: 340)) == 0)
        #expect(peak(s.render(frames: 110)) > 0.01)
        let saved = try s.snapshot()
        try s.restore(saved)
        s.send([0xb0, 16, 0] + tone)
        _ = s.render(frames: 440)
        #expect(peak(s.render(frames: 110)) == 0)
    }
}

@Test func xgExternalInputSelectionReleasesThePreviousMIDIPart() throws {
    let s = try Fixture.synth()
    func target(_ slot: Int, _ part: UInt8) -> [UInt8] {
        slot == 2 ? Wire.xg([2, 1, 0x5b, part]) : Wire.xg([3, UInt8(slot), 12, part])
    }
    func render(_ route: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + route + left)
        return s.render(frames: 512)
    }
    let dry = render([])
    for slot in 0...2 {
        let route = effect(slot, 0x4c)
        let wet = render(route)
        #expect(peak(dry, channel: 1) == 0 && peak(wet, channel: 1) > 0.01)
        var states = Set<Data>()
        for part: UInt8 in [64, 65, 127] {
            s.send(Wire.xgOn + route + target(slot, part))
            let state = try s.snapshot()
            states.insert(state)
            s.send(left)
            #expect(s.render(frames: 512).elementsEqual(dry))
            try s.restore(state)
            #expect(try s.snapshot() == state)
            s.advance(frames: 100)
            s.send(target(slot, 0) + left)
            #expect(s.render(frames: 512).elementsEqual(wet))
        }
        #expect(states.count == 3)
        for bad: UInt8 in [32, 63, 66, 126] {
            #expect(render(route + target(slot, bad)).elementsEqual(wet))
        }
    }
}

@Test func xgExternalInputSelectionLeavesSystemVariationSendsAlone() throws {
    let s = try Fixture.synth()
    func render(_ part: UInt8, system: Bool) -> [Float] {
        s.send(Wire.xgOn + effect(2, 0x49, 0) + Wire.xg([2, 1, 0x5a, 1]))
        s.send(Wire.xg([2, 1, 0x5b, part]))
        if !system { s.send(Wire.xg([2, 1, 0x5a, 0])) }
        s.send([0xb0, 94, 127] + tone)
        return s.render(frames: 512)
    }
    let off = render(127, system: false)
    let shared = render(127, system: true)
    #expect(!shared.elementsEqual(off))
    for external: UInt8 in [64, 65] {
        #expect(render(external, system: true).elementsEqual(shared))
        #expect(render(external, system: false).elementsEqual(off))
    }
}
