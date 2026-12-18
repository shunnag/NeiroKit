// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func partEQ(_ part: UInt8 = 0, bassGain: UInt8 = 64, trebleGain: UInt8 = 64,
                    bass: UInt8 = 12, treble: UInt8 = 54, hpf: UInt8 = 64) -> [UInt8] {
    var bytes: [UInt8] = []
    for (address, value): (UInt8, UInt8) in [(0x72, bassGain), (0x73, trebleGain), (0x76, bass), (0x77, treble)] {
        bytes += Wire.xg([8, part, address, value])
    }
    return bytes + Wire.xg([0x0a, part, 0x20, hpf])
}

private func drumEQ(_ setup: UInt8, _ key: UInt8) -> [UInt8] {
    var bytes: [UInt8] = []
    for (address, value): (UInt8, UInt8) in [(0x20, 127), (0x21, 5), (0x24, 40), (0x25, 49), (0x50, 68)] {
        bytes += Wire.xg([0x30 + setup, key, address, value])
    }
    return bytes
}

private func nrpnEQ(_ key: UInt8? = nil, channel: UInt8 = 0) -> [UInt8] {
    var bytes: [UInt8] = []
    for (p, v): (UInt8, UInt8) in [(48, 127), (49, 5), (52, 40), (53, 49), (36, 68)] {
        bytes += [0xb0 + channel, 99, key == nil ? 1 : p, 98, key ?? p, 6, v]
    }
    return bytes
}

private func play(_ channel: UInt8 = 0, _ key: UInt8 = 69, pan: UInt8 = 64) -> [UInt8] {
    [0xb0 + channel, 91, 0, 93, 0, 94, 0, 10, pan, 0x90 + channel, key, 96]
}

private func level(_ samples: [Float], channel: Int = 0) -> Double {
    var sum: Double = 0
    for i in stride(from: samples.count / 2 + channel, to: samples.count, by: 2) {
        let x = Double(samples[i])
        sum += x * x
    }
    return 10 * log10(sum / Double(samples.count / 4))
}

@Test func xgPartEQGainAndFrequenciesAreIndependentOfMasterEQ() throws {
    let s = try Fixture.synth()
    func render(_ patch: [UInt8], _ key: UInt8 = 69) -> Double {
        s.send(Wire.xgOn + patch + play(0, key))
        return level(s.render(frames: 16_000))
    }
    let dry = render([])
    for v: UInt8 in [0, 1, 32, 63, 64, 65, 96, 126, 127] {
        let gain = Double(Int(v) - 64) * (v < 64 ? 12.0 / 64 : 12.0 / 63)
        let low = render(partEQ(bassGain: v, bass: 40))
        #expect(abs(low - dry - gain) < 0.11)
        let high = render(partEQ(trebleGain: v, treble: 28), 105)
        #expect(abs(high - render([], 105) - gain) < 0.11)
    }
    #expect(abs(render(partEQ(bassGain: 127, bass: 4)) - dry) < 0.01)
    #expect(abs(render(partEQ(trebleGain: 127, treble: 58)) - dry) < 0.01)
    let master = Wire.xg([2, 64, 1, 70]) + Wire.xg([2, 64, 2, 40])
    #expect(abs(render(master + partEQ(bassGain: 127, bass: 40)) - dry - 18) < 0.15)
}

@Test func xgPartEQHighPassAndNeutralSettingsAreDistinct() throws {
    let s = try Fixture.synth()
    func render(_ value: UInt8, _ key: UInt8 = 69) -> [Float] {
        s.send(Wire.xgOn + partEQ(hpf: value) + play(0, key))
        return s.render(frames: 8192)
    }
    let original = render(64)
    #expect(render(0) == original)
    #expect(abs(level(render(65)) - level(original)) < 0.01)
    #expect(level(render(108)) < level(original) - 24)
    #expect(level(render(127)) < level(original) - 60)
    #expect(level(render(108, 105)) > level(render(108, 57)) + 30)
}

@Test func xgVoiceEQSysExAndNRPNAgreeForHeldPartsAndDrumKeys() throws {
    let s = try Fixture.synth()
    func render(_ events: [UInt8], _ patch: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + events)
        _ = s.render(frames: 321)
        s.send(patch)
        return s.render(frames: 4023)
    }
    let eq = partEQ(bassGain: 127, trebleGain: 5, bass: 40, treble: 49, hpf: 68)
    let dry = render(play(), [])
    let actual = render(play(), eq)
    #expect(actual == render(play(), nrpnEQ()))
    #expect(level(actual) > level(dry) + 11)
    #expect(render(play(1), eq) == dry)
    let drums = play(9)
    let original = render(drums, [])
    let hit = render(drums, drumEQ(0, 69))
    #expect(level(hit) > level(original) + 11)
    #expect(hit == render(drums, nrpnEQ(69, channel: 9)))
    #expect(original == render(drums, drumEQ(0, 70)))
    #expect(original == render(drums, drumEQ(3, 69)))
    #expect(original == render(drums, nrpnEQ(channel: 9)))
    #expect(original == render(drums, partEQ(9, bassGain: 127, bass: 40)))
}

@Test func xgVoiceEQKeepsSeparateLayerHistoryAcrossBlocksAndReuse() throws {
    let s = try Fixture.synth(polyphony: 2)
    let effects = partEQ(bassGain: 127, trebleGain: 0, bass: 40, treble: 40, hpf: 91)
    func playBoth(_ blocks: [Int]) -> [Float] {
        s.send(Wire.xgOn + effects + play(0, 52) + [0x90, 76, 99])
        var data: [Float] = []
        for _ in 0..<4 {
            for n in blocks { data += s.render(frames: n) }
            s.send([0x90, 69, 127, 60, 83])
        }
        return data
    }
    let reference = playBoth([997])
    #expect(peak(reference) > 0.01)
    #expect(reference == playBoth([1, 17, 511, 75, 329, 64]))
    #expect(reference == playBoth(Array(repeating: 1, count: 997)))
    s.send([0xb0, 120, 0] + play())
    let reused = s.render(frames: 1024)
    s.send(Wire.xgOn + effects + play())
    #expect(reused == s.render(frames: 1024))
}

@Test func xgVoiceEQDrumSSharingAndSetupResetFollowTheAddressedKit() throws {
    let s = try Fixture.synth()
    let sharing = Wire.xg([8, 2, 7, 2])
    let separate = Wire.xg([8, 2, 7, 3])
    func hit(_ channel: UInt8, _ config: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + config + play(channel))
        return s.render(frames: 2048)
    }
    let dry = hit(9, []), altered = hit(9, drumEQ(0, 69))
    #expect(level(altered) > level(dry) + 11)
    #expect(hit(2, sharing + drumEQ(0, 69)) == altered)
    #expect(hit(2, separate + drumEQ(0, 69)) == dry)
    #expect(hit(9, drumEQ(0, 69) + Wire.xg([0, 0, 0x7d, 0])) == dry)
    #expect(hit(9, drumEQ(0, 69) + Wire.xg([0, 0, 0x7d, 1])) == altered)
}

@Test func xgVoiceEQRejectsUnsupportedValuesAndOtherProfiles() throws {
    let s = try Fixture.synth()
    for profile in [MIDIProfile.xgLite, .xgLiteExtended, .gm, .sc88Pro, .automatic] {
        try s.configure(.init(profile: profile))
        let before = try s.snapshot()
        s.send(partEQ(bassGain: 127, hpf: 112) + drumEQ(0, 69))
        #expect(try before == s.snapshot())
    }
    try s.configure(.init(profile: .xg))
    let before = try s.snapshot()
    for payload: [UInt8] in [[8, 0, 0x76, 3], [8, 0, 0x76, 41], [8, 0, 0x77, 27], [8, 0, 0x77, 59],
                             [8, 32, 0x72, 80], [8, 0, 0x72, 80, 50], [10, 32, 0x20, 77],
                             [0x30, 12, 0x20, 0], [0x30, 92, 0x20, 127], [0x31, 62, 0x24, 41],
                             [0x32, 70, 0x25, 59], [0x34, 71, 0x50, 70]] {
        s.send(Wire.xg(payload))
        #expect(try before == s.snapshot())
    }
}

@Test func xgVoiceEQRemainsFiniteAtExtremeRatesAndRetunesOnRestore() throws {
    let bank = try Fixture.bank()
    let patch = partEQ(bassGain: 127, trebleGain: 127, bass: 4, treble: 58, hpf: 65)
    let source = try Synthesizer(soundFont: bank)
    source.send(Wire.xgOn + patch)
    let settings = try source.snapshot()
    for rate in [8000, 44_100, 96_000, 384_000] {
        let s = try Synthesizer(soundFont: bank, sampleRate: rate)
        try s.restore(settings)
        s.send(play())
        let actual = s.render(frames: 4096)
        #expect(peak(actual) > 0.01 && peak(actual) < 2)
        #expect(actual.allSatisfy { $0.isFinite })
        s.send(Wire.xgOn + patch + play())
        #expect(s.render(frames: 4096) == actual)
    }
}

@Test func xgVoiceEQResetsOnlyTheRequestedDrumsAfterEditsAndRestore() throws {
    let bank = try Wire.combined()
    func synth() throws -> Synthesizer {
        try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    }
    let initial = try synth()
    let clean = try initial.snapshot()
    func edit(_ s: Synthesizer, excluding: Set<UInt8> = []) {
        s.send(partEQ(0, bassGain: 93) + partEQ(31, treble: 29, hpf: 98))
        for setup: UInt8 in 0...3 where !excluding.contains(setup) {
            for key: UInt8 in [13, 31, 32, 63, 64, 91] {
                s.send(drumEQ(setup, key) + Wire.xg([0x30 + setup, key, 9, 1]))
            }
            // A changed corner also needs a reset with both gains flat.
            s.send(Wire.xg([0x30 + setup, 16, 0x24, 37]))
            s.send(Wire.xg([0x30 + setup, 69, 0x20, 93]) + Wire.xg([0x30 + setup, 69, 0x20, 64]))
        }
    }
    edit(initial)
    let saved = try initial.snapshot()
    #expect(saved != clean)
    let restored = try synth()
    try restored.restore(saved)
    let order: [UInt8] = [3, 0, 2, 1]
    for s in [initial, restored] {
        var cleared = Set<UInt8>()
        for i in order {
            let expected = try synth()
            cleared.insert(i)
            edit(expected, excluding: cleared)
            s.send(Wire.xg([0, 0, 0x7d, i]))
            #expect(try s.snapshot() == expected.snapshot())
        }
        #expect(try s.snapshot() != clean)
        s.send(Wire.xgOn)
        #expect(try s.snapshot() == clean)
    }
}
