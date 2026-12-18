// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

@Test func sparseVoicesSurviveTrimmingAndAnIdleInstrumentCanRestart() throws {
    let small = try Fixture.synth(polyphony: 8)
    let large = try Fixture.synth(polyphony: 1024)
    for s in [small, large] {
        #expect(s.render(frames: 73).allSatisfy { $0 == 0 })
        s.send([0x90, 60, 110, 0x91, 62, 110, 0x92, 67, 110, 0x93, 69, 110])
        _ = s.render(frames: 128)
        s.send([0xb1, 120, 0, 0xb3, 120, 0])
        #expect(s.activeVoices == 2)
        s.send([0xe2, 0, 68, 0x91, 65, 91])
        #expect(s.activeVoices == 3)
    }
    let reference = small.render(frames: 513)
    #expect(peak(reference) > 0)
    #expect(large.render(frames: 513) == reference)
    for s in [small, large] {
        s.send([0xb0, 120, 0, 0xb1, 120, 0, 0xb2, 120, 0])
        #expect(s.activeVoices == 0)
        #expect(s.render(frames: 97).allSatisfy { $0 == 0 })
        s.send([0x90, 65, 105])
        #expect(peak(s.render(frames: 128)) > 0)
        s.releaseNotes()
        s.advance(frames: 44_000)
        #expect(s.activeVoices == 0)
    }
}

@Test func mutedVoicesProduceBitExactSilence() throws {
    let synth = try Fixture.synth(polyphony: 8)
    synth.send([0x90, 60, 127])
    let audible = synth.render(frames: 256)
    #expect(audible.contains { $0 > 0 } && audible.contains { $0 < 0 })
    synth.setGain(0)
    #expect(synth.activeVoices > 0)
    #expect(synth.render(frames: 257).allSatisfy { $0.bitPattern == 0 })
    var left = [Float](repeating: 1, count: 129)
    var right = left
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            synth.render(left: l, right: r)
        }
    }
    #expect(left.allSatisfy { $0.bitPattern == 0 })
    #expect(right.allSatisfy { $0.bitPattern == 0 })
    synth.setGain(1)
    #expect(peak(synth.render(frames: 256)) > 0)
}

/// Compare large and irregular requests to single-frame requests through
/// envelope, loop and filter changes. VoiceChecks also tests scalar ticks.
@Test func batchedRenderingPreservesIndividualSamples() throws {
    for depth in [16, 24] {
        for loop in [0, 1, 3] {
            let parameters: [Fixture.Generator] = [
                (5, 30), (7, -100), (8, 9_300), (9, 30), (10, 133), (11, 522), (13, 11),
                (21, -32768), (23, -32768), (25, -7_100), (27, -6_800), (28, 510),
                (33, -10_000), (34, -9_600), (35, -9_200), (36, -5_500), (37, 12),
                (38, -6_400), (54, loop), (53, 0)
            ]
            let bank = try Fixture.bank(Fixture.sf2(depth: depth, zones: [.init(generators: parameters)]))
            let ready = try bank.preparing([.init(bank: 0, program: 0)])
            for rate in [11_025, 48_000, 96_000] {
                let plain = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 8)
                let batched = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 8)
                let decoded = try Synthesizer(soundFont: ready, sampleRate: rate, polyphony: 8)
                let all = [plain, batched, decoded]
                func compare(_ count: Int) {
                    let samples = (0..<count).flatMap { _ in plain.render(frames: 1) }
                    #expect(samples.elementsEqual(batched.render(frames: count)))
                    #expect(samples.elementsEqual(decoded.render(frames: count)))
                    #expect(all.allSatisfy { $0.activeVoices == plain.activeVoices })
                }
                for s in all { s.send([0x90, 42, 90, 71, 97, 106, 110]) }
                compare(377)
                for s in all { s.send([0xe0, 127, 99, 0xb0, 1, 111, 91, 112]) }
                compare(519)
                for s in all { s.advance(frames: 99) }
                compare(367)
                for s in all { s.releaseNotes() }
                compare(2_001)
            }
        }
    }
}

@Test func steadyFilterTracksScalarOutputAcrossControllerAndEnvelopeChanges() throws {
    let shape: [Fixture.Generator] = [
        (8, 8_600), (9, 90), (33, -32768), (34, -8_100), (35, -32768),
        (36, -5_400), (37, 70), (38, -7_200), (54, 1), (53, 0)
    ]
    let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: [.init(generators: shape)]))
    let ref = try Synthesizer(soundFont: bank, sampleRate: 96_000)
    let mapped = try Synthesizer(soundFont: bank, sampleRate: 96_000)
    let ready = try bank.preparing([.init(bank: 0, program: 0)])
    let decoded = try Synthesizer(soundFont: ready, sampleRate: 96_000)
    func play(_ message: [UInt8], _ frames: Int) {
        for synth in [ref, mapped, decoded] { synth.send(message) }
        let expected = (0..<frames).flatMap { _ in ref.render(frames: 1) }
        #expect(expected.elementsEqual(mapped.render(frames: frames)))
        #expect(expected.elementsEqual(decoded.render(frames: frames)))
    }
    play([0x90, 40, 111, 69, 87, 89, 99], 4097)
    play([0xb0, 1, 92], 733)
    play([0xb0, 1, 0, 11, 69], 984)
    play([0xe0, 127, 127], 383)
    play([0xb0, 123, 0], 5341)
    #expect(decoded.activeVoices == 0)
}

@Test func loopsShorterThanTheSincWindowKeepTheirHistory() throws {
    for length in [1, 2, 3, 15, 17, 31, 32, 33] {
        // Source 0 spans 0..<100. Loop a short middle segment until key-up,
        // then keep the correct history while advancing into the release.
        let shape: [Fixture.Generator] = [
            (2, 28), (3, 28 + length - 100), (33, -32768), (34, -32768),
            (35, -32768), (38, -5_000), (54, 3), (53, 0)
        ]
        let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: [.init(generators: shape)]))
        let original = try Synthesizer(soundFont: bank)
        let copy = try Synthesizer(soundFont: bank.preparing([.init(bank: 0, program: 0)]))
        for s in [original, copy] { s.send([0x90, 67, 120]) }
        let samples = original.render(frames: 379)
        #expect(peak(samples) > 0)
        #expect(copy.render(frames: 379) == samples)
        for s in [original, copy] { s.releaseNotes() }
        let tail = original.render(frames: 222)
        #expect(copy.render(frames: 222) == tail)
        #expect(original.activeVoices == 0 && copy.activeVoices == 0)
    }
}
