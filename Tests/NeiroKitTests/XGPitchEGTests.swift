// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func pitch(_ initial: UInt8, _ attack: UInt8, _ release: UInt8, _ time: UInt8,
                   part: UInt8 = 0) -> [UInt8] {
    var bytes: [UInt8] = []
    for (i, value) in [initial, attack, release, time].enumerated() {
        bytes += Wire.xg([8, part, UInt8(0x69 + i), value])
    }
    return bytes
}

private func sustained(_ delay: Int = -32768) throws -> Synthesizer {
    let zone = Fixture.Zone(generators: [(33, delay), (34, -32768), (35, -32768),
                                          (38, 1200), (54, 1), (53, 0)])
    return try Fixture.synth(Fixture.sf2(zones: [zone]))
}

private let begin: [UInt8] = [0xb0, 91, 0, 0x90, 69, 127]
private let end: [UInt8] = [0x80, 69, 0]

@Test func xgPitchEGStartsAboveOrBelowAndReturnsToTheKey() throws {
    let s = try sustained()
    for initial: UInt8 in [32, 96] {
        s.send(Wire.xgOn + pitch(initial, 104, 64, 64) + begin)
        let start = frequency(s.render(frames: 1408))
        _ = s.render(frames: 11_968)
        let middle = frequency(s.render(frames: 1408))
        _ = s.render(frames: 14_080)
        let held = frequency(s.render(frames: 4096))
        if initial > 64 {
            #expect(start > 845 && start < 890)
            #expect(middle > 614 && middle < 630)
        } else {
            #expect(start > 215 && start < 232)
            #expect(middle > 305 && middle < 318)
        }
        #expect(abs(held - 440) < 1)
    }
}

@Test func xgPitchEGAppliesReleaseToTheSoundingTailOnlyOnce() throws {
    let s = try sustained()
    s.send(Wire.xgOn + pitch(64, 64, 96, 94) + begin + [0xb0, 64, 127])
    _ = s.render(frames: 1024)
    s.send(end)
    #expect(abs(frequency(s.render(frames: 18_000)) - 440) < 1)
    s.send([0xb0, 64, 0])
    let start = frequency(s.render(frames: 1200))
    #expect(start > 440 && start < 486)
    _ = s.render(frames: 5_140)
    s.send([0xb0, 64, 0, 66, 0])
    let half = frequency(s.render(frames: 1400))
    #expect(half > 610 && half < 635)
    _ = s.render(frames: 6_400)
    #expect(abs(frequency(s.render(frames: 4000)) - 880) < 1)
    _ = s.render(frames: 90_000)
    #expect(s.activeVoices == 0)
}

@Test func xgPitchEGPreservesPitchOnEarlyKeyUpAndCombinesWithBend() throws {
    let s = try sustained()
    s.send(Wire.xgOn + pitch(96, 114, 32, 104) + begin)
    let before = frequency(s.render(frames: 1100))
    s.releaseNotes()
    let after = frequency(s.render(frames: 1100))
    #expect(before > 850 && after > 805 && after <= before)
    _ = s.render(frames: 28_000)
    #expect(abs(frequency(s.render(frames: 3600)) - 220) < 1)
    s.send([0xe0, 127, 127])
    #expect(abs(frequency(s.render(frames: 3600)) - 246.94) < 1)
}

@Test func xgPitchEGUsesTheLevelOnKeyDownAndTheReleaseOnDamping() throws {
    let s = try sustained()
    s.send(Wire.xgOn + begin)
    _ = s.render(frames: 512)
    s.send(pitch(96, 127, 32, 0))
    #expect(abs(frequency(s.render(frames: 2048)) - 440) < 1)
    s.send(end)
    _ = s.render(frames: 64)
    #expect(abs(frequency(s.render(frames: 2048)) - 220) < 1)
}

@Test func xgPitchEGCombinesWithPortamentoAndVibratoForAnyBlockSize() throws {
    let s = try sustained(-9000)
    let prior: [UInt8] = [0xb0, 5, 63, 65, 127, 84, 55, 1, 90]
    func render(_ blocks: [Int], _ count: Int) -> [Float] {
        var pcm: [Float] = [], remaining = count, i = 0
        while remaining > 0 {
            let n = min(blocks[i % blocks.count], remaining)
            pcm += s.render(frames: n)
            remaining -= n
            i += 1
        }
        return pcm
    }
    func play(_ blocks: [Int]) -> [Float] {
        s.send(Wire.xgOn + pitch(0, 76, 127, 92) + prior + begin)
        let played = render(blocks, 3079)
        s.send(end)
        return played + render(blocks, 16_071)
    }
    let reference = play([2048])
    #expect(peak(reference) > 0.01)
    #expect(play([1, 3, 64, 17, 31, 19, 257, 512]) == reference)
    #expect(play([64]) == reference)
    #expect(play([1]) == reference)
}

@Test func xgPitchEGAdvancesInSilenceAndWaitsForTheSampleOnset() throws {
    let s = try sustained(-3600) // 5,500 frames of sample delay
    let message = Wire.xgOn + pitch(96, 94, 32, 98) + begin
    s.send(message)
    #expect(peak(s.render(frames: 5500)) == 0)
    let start = frequency(s.render(frames: 1024))
    #expect(start > 842 && start < 885)
    _ = s.render(frames: 1137)
    let reference = s.render(frames: 5000)
    s.send(message)
    s.advance(frames: 7661)
    let actual = s.render(frames: 5000)
    // The synthesizer deliberately fades in after silent advance.
    #expect(actual.dropFirst(2 * 128).elementsEqual(reference.dropFirst(2 * 128)))
}

@Test func xgPitchEGLeavesOtherPartsDrumsAndPortableProfilesUntouched() throws {
    let s = try sustained()
    for profile in [MIDIProfile.xgLite, .xgLiteExtended, .sc88Pro, .gm, .automatic] {
        try s.configure(.init(profile: profile))
        let before = try s.snapshot()
        s.send(pitch(0, 106, 127, 93))
        #expect(try before == s.snapshot())
    }
    try s.configure(.init(profile: .xg))
    let drums: [UInt8] = [0xb9, 91, 0, 0x99, 69, 124]
    for (part, events): (UInt8, [UInt8]) in [(9, drums), (1, begin), (31, begin)] {
        s.send(Wire.xgOn + events)
        let original = s.render(frames: 4096)
        #expect(peak(original) > 0.01)
        s.send(Wire.xgOn + pitch(127, 84, 0, 87, part: part) + events)
        #expect(s.render(frames: 4096) == original)
    }
}
