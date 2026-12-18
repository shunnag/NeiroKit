// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

// Keep the amplitude independent of velocity. At 2,640 Hz the cutoff
// difference across the switch is audible even with a single sine wave.
private let fixedLevel = [0x0502, 48, 0, 0, 0]
private func cutoff(_ amount: Int, switched: Bool) -> [Int] {
    [0x0102, 8, amount, switched ? 0x0d02 : 0, 0]
}

private func velocityBank(_ minor: UInt8, global: [[Int]] = [], local: [[Int]] = [],
                          preset: [[Int]] = [], forced: Int? = nil) throws -> SoundFont {
    let patch = Fixture.Patch(name: "Probe", bank: 0, program: 0,
                              zones: [.init(generators: [(41, 0)], modulators: preset)])
    var generators = Fixture.base + [(8, 10720)]
    if let forced { generators.append((47, forced)) }
    let zones = [
        Fixture.Zone(generators: [], modulators: [fixedLevel] + global),
        Fixture.Zone(generators: generators + [(53, 0)], modulators: local)
    ]
    var data = Fixture.sf2(cycles: 6, patches: [patch], zones: zones)
    let version = try #require(data.range(of: Data("ifil".utf8)))
    data[version.upperBound + 6] = minor
    return try Fixture.bank(data)
}

private func playVelocity(_ s: Synthesizer, _ v: UInt8) -> [Float] {
    s.reset()
    s.send([0x90, 69, v])
    return s.render(frames: 512)
}

@Test func velocityFilterDefaultsMatchTheExplicitRoutesInEachRevision() throws {
    for minor: UInt8 in [1, 4] {
        let route = cutoff(-2400, switched: minor == 1)
        let a = try Synthesizer(soundFont: velocityBank(minor), sampleRate: 44000)
        let b = try Synthesizer(soundFont: velocityBank(minor, local: [route]), sampleRate: 44000)
        for v: UInt8 in 1...127 {
            let pcm = playVelocity(a, v)
            #expect(peak(pcm) > 0)
            #expect(pcm == playVelocity(b, v))
        }
        let top = playVelocity(a, 127)
        #expect((playVelocity(a, 64) == top) == (minor == 1))
        #expect(playVelocity(a, 63) != top)
        #expect(playVelocity(a, 31) != playVelocity(a, 63))
    }
}

@Test func velocityFilterOverridesAreScopedToTheMatchingInstrumentRoute() throws {
    for minor: UInt8 in [1, 4] {
        let silent = cutoff(0, switched: minor == 1)
        let unrelated = cutoff(0, switched: minor != 1)
        let custom = cutoff(-7200, switched: minor == 1)
        let normal = try Synthesizer(soundFont: velocityBank(minor))
        let cancelled = try Synthesizer(soundFont: velocityBank(minor, global: [custom], local: [silent]))
        let global = try Synthesizer(soundFont: velocityBank(minor, global: [silent]))
        let mismatched = try Synthesizer(soundFont: velocityBank(minor, local: [unrelated]))
        let fromPreset = try Synthesizer(soundFont: velocityBank(minor, preset: [silent]))
        let edited = try Synthesizer(soundFont: velocityBank(minor, global: [silent], local: [custom]))
        let dry = playVelocity(normal, 127)
        for v: UInt8 in [1, 31, 63, 64, 95, 127] {
            let expected = playVelocity(normal, v)
            #expect(playVelocity(cancelled, v) == dry)
            #expect(playVelocity(global, v) == dry)
            #expect(playVelocity(mismatched, v) == expected)
            #expect(playVelocity(fromPreset, v) == expected)
            if v == 63 { #expect(playVelocity(edited, v) != expected) }
        }
    }
}

@Test func velocityFilterOldBankAddsIndependentContinuousRoutes() throws {
    let zero = cutoff(0, switched: true)
    let continuous = cutoff(-7200, switched: false)
    let expected = try Synthesizer(soundFont: velocityBank(4, local: [continuous]))
    let replaced = try Synthesizer(soundFont: velocityBank(1, global: [zero, continuous]))
    let mixed = try Synthesizer(soundFont: velocityBank(1, local: [continuous]))
    let offset = try Synthesizer(soundFont: velocityBank(1, preset: [continuous]))
    for v: UInt8 in [15, 47, 63, 64, 95, 127] {
        let pcm = playVelocity(expected, v)
        #expect(playVelocity(replaced, v) == pcm)
        let layered = playVelocity(mixed, v)
        #expect(playVelocity(offset, v) == layered)
        #expect((layered == pcm) == (v >= 64))
    }
}

@Test func velocityFilterUsesTheEffectiveVelocityAndSurvivesPreparation() throws {
    for v: UInt8 in [63, 64] {
        let bank = try velocityBank(1, forced: Int(v))
        let ref = try Synthesizer(soundFont: velocityBank(1), sampleRate: 44000)
        let expected = playVelocity(ref, v)
        let other: UInt8 = 127 - v
        #expect(playVelocity(ref, other) != expected)
        let mapped = try Synthesizer(soundFont: bank, sampleRate: 44000)
        #expect(playVelocity(mapped, other) == expected)
        let piano = SoundFontAddress(bank: 0, program: 0)
        let ready = try bank.preparing([piano])
        let live = try LiveInstrument(prepared: ready, sampleRate: 44000)
        #expect(live.send(0x90, 69, other))
        var rendered = [Float](repeating: .nan, count: expected.count)
        rendered.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(rendered == expected)
    }
}
