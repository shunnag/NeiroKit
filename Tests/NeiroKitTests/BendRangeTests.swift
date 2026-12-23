// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let selectWidth: [UInt8] = [0xb0, 101, 0, 100, 0]
private let dryKey: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 116]
private let high: [UInt8] = [0xe0, 127, 127]
private let low: [UInt8] = [0xe0, 0, 0]

private func pitch(_ s: Synthesizer) -> Double {
    _ = s.render(frames: 128)
    return frequency(s.render(frames: 8_800))
}

@Test func bendRangeUsesWholeSemitonesOnGSAndXGReceivers() throws {
    let sf = try Fixture.bank()
    let modes: [MIDIProfile] = [.sc55, .sc55Map, .sc88, .sc88Pro, .xg, .xgLite, .xgLiteExtended]
    for mode in modes {
        let s = try Synthesizer(soundFont: sf, sampleRate: 44_000, configuration: .init(profile: mode))
        s.send(selectWidth + [6, 12, 38, 50] + high + dryKey)
        #expect(abs(pitch(s) - 880) < 1, "\(mode)")
        s.send(low + [0xb0, 38, 99])
        #expect(abs(pitch(s) - 220) < 1, "\(mode)")
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        s.send(dryKey)
        #expect(abs(pitch(s) - 220) < 1, "\(mode)")
        s.send([0xb0, 6, 0, 38, 127])
        #expect(abs(pitch(s) - 440) < 1, "\(mode)")
    }
}

@Test func bendRangeKeepsCentsForGMAndUnspecifiedInput() throws {
    let s = try Fixture.synth()
    for reset: [UInt8] in [[], Wire.gm, Wire.gsReset, Wire.xgOn] {
        s.reset()
        s.send(reset + selectWidth + [6, 0, 38, 50] + dryKey + high)
        let isWhole = reset == Wire.gsReset || reset == Wire.xgOn
        #expect(abs(pitch(s) - (isWhole ? 440 : 452.893)) < 1)
        s.send(low)
        #expect(abs(pitch(s) - (isWhole ? 440 : 427.474)) < 1)
    }
}

@Test func bendRangeDoesNotMaskFineTuningOrAssignableControllers() throws {
    let s = try Fixture.synth()
    let fine: [UInt8] = [0xb0, 101, 0, 100, 1, 6, 64, 38, 127]
    for reset in [Wire.gsReset, Wire.xgOn] {
        s.send(reset + selectWidth + [6, 0, 38, 50] + fine + dryKey + high)
        // 127 steps in a 14-bit fine tune give a little over 1.5 cents.
        let expected = 440 * exp2(127.0 / (8192 * 12))
        let hz = frequency(s.render(frames: 44_000))
        #expect(abs(hz - expected) < 0.03)
    }
    // An ignored LSB between modulation ticks must leave a held note alone.
    let reference = try Fixture.synth()
    let stream = Wire.xgOn + selectWidth + [6, 2, 0xb0, 1, 86] + dryKey + high
    for synth in [s, reference] {
        synth.send(stream)
        _ = synth.render(frames: 12_357)
    }
    s.send([0xb0, 38, 99])
    #expect(s.render(frames: 4096) == reference.render(frames: 4096))

    // Assign CC38 to the pitch destination independently of Data Entry.
    s.send(Wire.xgOn + Wire.xg([8, 0, 0x59, 38]) + Wire.xg([8, 0, 0x5a, 76]))
    s.send(selectWidth + [6, 0] + dryKey + high)
    #expect(abs(pitch(s) - 440) < 1)
    s.send([0xb0, 38, 127])
    #expect(abs(pitch(s) - 880) < 1)
    s.send([0xb0, 38, 0])
    #expect(abs(pitch(s) - 440) < 1)
}

@Test func bendRangeFollowsTheReceivingModuleInGSDualMode() throws {
    let s = try Fixture.synth()
    s.send(Wire.gs([0, 0, 127, 1]))
    s.send(Wire.gm, port: .b)
    let settings = selectWidth + [6, 0, 38, 50] + high
    for port in [MIDIPort.a, .b] { s.send(settings, port: port) }
    let saved = try s.snapshot()
    s.send(dryKey)
    #expect(abs(pitch(s) - 440) < 1)
    try s.restore(saved)
    s.send(dryKey, port: .b)
    #expect(abs(pitch(s) - 452.893) < 1)
}

@Test func bendRangeRespectsGSBoundsAndSeparateXGSettings() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset + selectWidth + [6, 12, 6, 25, 38, 90] + dryKey + low)
    #expect(abs(pitch(s) - 220) < 1)
    s.send(selectWidth + [6, 24, 96, 0, 100, 2, 6, 76, 6, 39, 6, 89])
    #expect(abs(pitch(s) - 220) < 1)
    s.send([0xb0, 6, 40, 97, 127] + high)
    #expect(abs(pitch(s) - 440) < 1)
    // XG accepts a wider RPN range and a signed Part Bend Pitch Control.
    s.send(Wire.xgOn + selectWidth + [6, 36, 38, 50] + dryKey + low)
    #expect(abs(pitch(s) - 55) < 1)
    s.send(Wire.xg([8, 0, 0x23, 52]))
    #expect(abs(pitch(s) - 880) < 1)
}

@Test func switchingFromNRPNAndResettingControllersKeepsTheTuning() throws {
    let s = try Fixture.synth()
    for reset in [Wire.xgOn, Wire.gsReset] {
        // Select a neutral filter edit before setting a one-octave bend.
        s.send(reset + [0xb0, 99, 1, 98, 32, 6, 64])
        s.send(selectWidth + [6, 12, 38, 50])
        // Fine tuning is a 14-bit value. Repeating CC38 replaces the low bits.
        s.send([0xb0, 101, 0, 100, 1, 6, 96, 38, 64, 38, 64])
        s.send([0xb0, 101, 127, 100, 127, 6, 64, 38, 0])
        s.send(dryKey)
        let expected = 440 * exp2((4096.0 + 64) / (8192 * 12))
        #expect(abs(frequency(s.render(frames: 44_000)) - expected) < 0.03)

        // CC121 centers the wheel and clears the selection. Data Entry
        // will not change the saved width or tuning until selected again.
        s.send(selectWidth + low)
        #expect(abs(frequency(s.render(frames: 44_000)) - expected / 2) < 0.03)
        s.send([0xb0, 121, 0, 6, 2, 38, 0])
        #expect(abs(frequency(s.render(frames: 44_000)) - expected) < 0.03)
        s.send(low)
        #expect(abs(frequency(s.render(frames: 44_000)) - expected / 2) < 0.03)
    }
}
