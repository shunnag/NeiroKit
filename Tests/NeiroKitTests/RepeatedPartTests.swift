// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func layeredPiano(_ depth: Int) throws -> SoundFont {
    let zones = (0..<2).map { lane -> Fixture.Zone in
        let parameters: [Fixture.Generator] = [
            (8, 7_600 + lane * 900), (9, 52 + lane * 25), (11, -1_000),
            (25, -32_768), (26, -32_768), (27, -32_768), (28, 0), (29, 750)
        ]
        return .init(generators: parameters + Fixture.base + [(53, lane)])
    }
    let bank = try Fixture.bank(Fixture.sf2(depth: depth, zones: zones))
    return try bank.preparing([.init(bank: 0, program: 0)])
}

private func layerChord(_ parts: [UInt8], first: UInt8 = 48) -> [UInt8] {
    var bytes: [UInt8] = []
    for key in first..<(first + 16) {
        for part in parts { bytes += [0x90 | part, key, 106] }
    }
    return bytes
}

private func layerControls(_ parts: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = []
    for p in parts {
        bytes += [0xb0 | p, 7, 34 + 7 * p, 10, 10 + 13 * p, 74, 28 + 9 * p, 91, 0, 93, 0]
    }
    return bytes
}

private func sameLayerSamples(_ left: [Float], _ right: [Float]) -> Bool {
    left.elementsEqual(right) { $0.bitPattern == $1.bitPattern }
}

@Test func coincidentPartsKeepIndependentFiltersAcrossEditsAndRestore() throws {
    let parts: [UInt8] = Array(0..<8)
    let bank = try layeredPiano(24)
    let single = try Synthesizer(soundFont: bank, sampleRate: 96_000, polyphony: 256)
    let block = try Synthesizer(soundFont: bank, sampleRate: 96_000, polyphony: 256)
    func play(_ bytes: [UInt8], _ count: Int) {
        single.send(bytes)
        block.send(bytes)
        let expected = (0..<count).flatMap { _ in single.render(frames: 1) }
        #expect(peak(expected) > 0)
        #expect(sameLayerSamples(expected, block.render(frames: count)))
        #expect(single.activeVoices == block.activeVoices)
    }
    play(Wire.xgOn + layerControls(parts) + layerChord(parts), 193)
    #expect(block.activeVoices == 256)
    let settings = try block.snapshot()
    play([0xe1, 99, 82, 0xb2, 7, 97, 74, 31, 0xb4, 10, 120], 129)
    play([0xe1, 0, 64, 0xb6, 1, 89, 0x83, 54, 0], 95)
    play([0xb2, 120, 0, 0xb6, 1, 0] + layerChord([2], first: 50), 137)
    for instrument in [single, block] {
        try instrument.restore(settings)
        #expect(instrument.activeVoices == 0)
    }
    play(layerChord(Array(parts.reversed())), 193)
    #expect(block.activeVoices == 256)
}

@Test func livePartsWithDifferentStartTimesMatchSingleFrameRenderingAtCapacity() throws {
    let bank = try layeredPiano(16)
    let config = MIDIConfiguration(profile: .xg)
    let reference = try Synthesizer(soundFont: bank, sampleRate: 48_000, polyphony: 256, configuration: config)
    let live = try LiveInstrument(prepared: bank, sampleRate: 48_000, polyphony: 256, configuration: config)
    live.refreshesInputDuringRender = true
    func play(_ messages: [UInt8], _ frames: Int) throws {
        reference.send(messages)
        for i in stride(from: 0, to: messages.count, by: 3) {
            try #require(live.send(messages[i], messages[i + 1], messages[i + 2]))
        }
        let expected = (0..<frames).flatMap { _ in reference.render(frames: 1) }
        var samples = [Float](repeating: 0, count: 2 * frames)
        samples.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(peak(expected) > 0)
        #expect(sameLayerSamples(samples, expected))
        #expect(live.overruns == 0)
    }
    try play(layerChord([0, 1, 2, 3]), 5)
    try play(layerChord([4, 5, 6, 7]), 161)
    #expect(reference.activeVoices == 256)
    try play([0xe2, 107, 83, 0xb3, 74, 94, 0x94, 72, 105, 0x95, 73, 110], 64)
    try play([0xb6, 10, 97, 0xb2, 64, 127, 0x82, 56, 0], 127)
    try play([0xb2, 64, 0, 0xe2, 0, 64, 0xb0, 120, 0] + layerChord([0]), 193)
    #expect(reference.activeVoices == 256)
}
