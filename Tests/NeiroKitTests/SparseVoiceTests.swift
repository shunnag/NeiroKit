// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func separatedLayers() throws -> SoundFont {
    // Each strike has two layers. The lower notes are in the same SF2
    // exclusive class. The higher notes can keep ringing independently.
    var zones: [Fixture.Zone] = []
    for shift in [0, 17] {
        let start: [Fixture.Generator] = [(43, 36 | (47 << 8)), (52, shift)]
        let end: [Fixture.Generator] = [(43, 60 | (76 << 8)), (52, shift)]
        zones.append(.init(generators: start + Fixture.base + [(57, 1), (53, 0)]))
        zones.append(.init(generators: end + Fixture.base + [(53, 0)]))
    }
    return try Fixture.bank(Fixture.sf2(zones: zones))
}

@Test func exclusiveAndOrdinaryLayersKeepTheirMixOrderAcrossEmptySlots() throws {
    let font = try separatedLayers()
    let reference = try Synthesizer(soundFont: font, sampleRate: 48_000, polyphony: 8)
    let large = try Synthesizer(soundFont: font, sampleRate: 48_000, polyphony: 1024)
    for s in [reference, large] {
        s.send([0xb0, 91, 0, 93, 0, 0xb1, 91, 0, 93, 0])
    }
    func compare(_ bytes: [UInt8], _ frames: Int, _ expected: Int) {
        reference.send(bytes)
        large.send(bytes)
        let a = reference.render(frames: frames)
        let b = large.render(frames: frames)
        #expect(a == b)
        #expect(large.activeVoices == expected)
        #expect(reference.activeVoices == expected)
        if expected > 0 { #expect(peak(b) > 0) }
    }
    compare([0x91, 46, 98], 319, 2)
    compare([0x90, 60, 111, 65, 105], 19, 6)
    compare([0x91, 42, 100], 64, 8)
    compare([0xb1, 10, 17, 11, 99], 256, 6)
    compare([0xb0, 120, 0], 1, 2)
    compare([0x90, 69, 90], 137, 4)
    compare([0xb1, 120, 0], 93, 2)
    compare([0x91, 44, 80], 61, 4)
    compare([0xb0, 120, 0, 0xb1, 120, 0], 71, 0)
}

@Test func exclusiveLayersCanEndDuringAdvanceOrStateRestoration() throws {
    let font = try separatedLayers()
    for capacity in [5, 64, 129, 1024] {
        let s = try Synthesizer(soundFont: font, sampleRate: 48_000, polyphony: capacity)
        let saved = try s.snapshot()
        s.send([0x90, 46, 115, 62, 119])
        s.advance(frames: 512)
        #expect(s.activeVoices == 4)
        s.send([0x80, 46, 0])
        s.advance(frames: 2048)
        #expect(s.activeVoices == 2)
        s.send([0x90, 42, 108])
        #expect(peak(s.render(frames: 64)) > 0)
        #expect(s.activeVoices == 4)
        try s.restore(saved)
        #expect(s.activeVoices == 0)
        #expect(peak(s.render(frames: 64)) == 0)
        s.send([0x90, 44, 98, 61, 107])
        #expect(peak(s.render(frames: 97)) > 0)
        #expect(s.activeVoices == 4)
        s.reset()
        #expect(s.activeVoices == 0)
    }
}
