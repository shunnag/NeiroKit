// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

// Use different PCM and filter settings on the two layers. Both layers
// start on the same sample, but their volume LFOs never share a clock.
@Test func vibratoKeepsIndividualSamplesThroughControllerEditsAndRelease() throws {
    func layer(_ n: Int, tremolo: Bool) -> Fixture.Zone {
        let shape: [Fixture.Generator] = [
            (6, 46), (8, 8_200 + n * 750), (9, 32), (11, 890),
            (13, tremolo ? (n == 0 ? 105 : -90) : 0),
            (21, -32_768), (22, 850 + n * 903), (23, -32_768), (24, 1_310),
            (25, -32_768), (26, -9_600), (27, -32_768), (28, -8_400), (29, 400), (30, -8_000)
        ]
        return .init(generators: shape + Fixture.base + [(53, n)])
    }
    for tremolo in [false, true] {
        let layers = [layer(0, tremolo: tremolo), layer(1, tremolo: tremolo)]
        let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: layers))
        let prepared = try bank.preparing([.init(bank: 0, program: 0)])
        for rate in [48_000, 96_000] {
            let reference = try Synthesizer(soundFont: bank, sampleRate: rate)
            let decoded = try Synthesizer(soundFont: prepared, sampleRate: rate)
            let mapped = try Synthesizer(soundFont: bank, sampleRate: rate)
            func play(_ bytes: [UInt8], _ frames: Int) {
                for s in [reference, decoded, mapped] { s.send(bytes) }
                let expected = (0..<frames).flatMap { _ in reference.render(frames: 1) }
                #expect(peak(expected) > 0)
                #expect(expected.elementsEqual(decoded.render(frames: frames)))
                #expect(expected.elementsEqual(mapped.render(frames: frames)))
                #expect(reference.activeVoices == decoded.activeVoices)
            }
            play(Wire.xgOn + [0xb0, 1, 96, 0x90, 55, 107, 60, 75], 517)
            play(Wire.xg([8, 0, 0x22, 48]) + [0xb0, 1, 127], 383)
            play([0xe0, 91, 83, 0xb0, 1, 72, 0x90, 68, 101], 257)
            for s in [reference, decoded, mapped] { s.advance(frames: 98) }
            play([0xb0, 1, 0, 64, 127, 0x80, 55, 0, 60, 0], 211)
            play([0xb0, 1, 91, 64, 0, 0x80, 68, 0], 1_033)
        }
    }
}

// Start a second part on a different control tick, then change just one
// wheel. An unsuitable neighbour must never change the first part.
@Test func staggeredVibratoAndDifferentPartDepthsPreserveSampleOrder() throws {
    let shape: [Fixture.Generator] = [
        (6, 37), (8, 8_900), (9, 60), (23, -32_768), (24, 650)
    ]
    let zone = Fixture.Zone(generators: shape + Fixture.base + [(53, 0)])
    let bank = try Fixture.bank(Fixture.sf2(zones: [zone]))
    let ready = try bank.preparing([.init(bank: 0, program: 0)])
    for gap in [5, 16] {
        let single = try Synthesizer(soundFont: ready, sampleRate: 96_000)
        let block = try Synthesizer(soundFont: ready, sampleRate: 96_000)
        func play(_ bytes: [UInt8], _ frames: Int) {
            single.send(bytes)
            block.send(bytes)
            let expected = (0..<frames).flatMap { _ in single.render(frames: 1) }
            #expect(expected.elementsEqual(block.render(frames: frames)))
        }
        play(Wire.xgOn + [0xb0, 1, 88, 0x90, 57, 99], gap)
        play([0xb1, 1, 88, 0x91, 57, 75], 723)
        #expect(block.activeVoices == 2)
        play(Wire.xg([8, 1, 0x22, 64]) + [0xb1, 1, 127], 911)
        play([0xb0, 1, 0, 0xe1, 0, 40, 0x80, 57, 0], 265)
        play([0x81, 57, 0], 1_200)
    }
}
