// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func panBank(stereo: Bool = false, internalPan: Int = 0,
                     instrument: Int? = nil, preset: Int? = nil) throws -> Synthesizer {
    func route(_ amount: Int?) -> [[Int]] {
        amount.map { [[0x028a, 17, $0, 0, 0]] } ?? []
    }
    let patch = Fixture.Patch(name: "Panning", bank: 0, program: 0, zones: [
        .init(generators: [(17, internalPan), (41, 0)], modulators: route(preset))
    ])
    let pan = stereo ? [-500, 500] : [0]
    let zones = pan.enumerated().map { i, position in
        Fixture.Zone(generators: Fixture.base + [(17, position), (53, i)],
                     modulators: route(instrument))
    }
    return try Fixture.synth(Fixture.sf2(patches: [patch], zones: zones))
}

private func panned(_ synth: Synthesizer, _ pan: UInt8) -> [Float] {
    synth.reset()
    synth.send([0xb0, 10, pan, 0x90, 69, 120])
    return synth.render(frames: 512)
}

@Test func panControllerDefaultAndCustomAmountsAreDifferent() throws {
    let regular = try panBank()
    let wider = try panBank(instrument: 1000)
    let fixed = try panBank(instrument: 0)
    let center = panned(regular, 64)
    #expect(peak(center) > 0.01)
    for v: UInt8 in [0, 32, 64, 96, 127] { #expect(panned(fixed, v) == center) }
    #expect(panned(wider, 64) == center)
    #expect(panned(wider, 32) == panned(regular, 0))
    #expect(panned(wider, 96) == panned(regular, 127))
    #expect(peak(panned(regular, 32), channel: 1) > 0.01)
    #expect(peak(panned(regular, 96)) > 0.01)
    #expect(peak(panned(wider, 32), channel: 1) < 1e-7)
    #expect(peak(panned(wider, 96)) < 1e-7)
}

@Test func panControllerCanMoveBothLayersOfAStereoPairToOneSide() throws {
    // Two tones, hard left and hard right. The default moves the far
    // layer to the center at full travel. A doubled span moves both.
    let regular = try panBank(stereo: true)
    let wider = try panBank(stereo: true, instrument: 1000)
    let additive = try panBank(stereo: true, preset: 500)
    let reversed = try panBank(stereo: true, instrument: -1000)
    for (v, offset): (UInt8, Int) in [(0, -1000), (16, -750), (32, -500), (48, -250), (64, 0), (127, 1000)] {
        let expected = panned(try panBank(stereo: true, internalPan: offset), 64)
        #expect(panned(wider, v) == expected)
        #expect(panned(additive, v) == expected)
    }
    #expect(peak(panned(regular, 0), channel: 1) > 0.01)
    #expect(peak(panned(regular, 127)) > 0.01)
    #expect(peak(panned(wider, 0), channel: 1) < 1e-7)
    #expect(peak(panned(wider, 127)) < 1e-7)
    #expect(panned(reversed, 0) == panned(wider, 127))
    #expect(panned(reversed, 127) == panned(wider, 0))
}

@Test func heldNoteCustomRoutesSurvivePreparationAndReadBothSources() throws {
    // Compare with a forced full refresh (polyphonic pressure is unused).
    // These changes arrive after note-on, so testing only the initial
    // generator values would miss an uninitialized dependency mask.
    let zones = [Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: [
        [0x028a, 17, 1000, 0, 0],
        [2, 8, -6400, 0x00db, 0],
        [0x008b, 52, 200, 0x0081, 0],
        [0x00dd, 48, 100, 0, 0]
    ])]
    let source = try Fixture.bank(Fixture.sf2(zones: zones))
    let ready = try source.preparing([SoundFontAddress(bank: 0, program: 0)])
    let reference = try Synthesizer(soundFont: source, sampleRate: 44000)
    let direct = try Synthesizer(soundFont: source, sampleRate: 44000)
    let prepared = try Synthesizer(soundFont: ready, sampleRate: 44000)
    let live = try LiveInstrument(prepared: ready, sampleRate: 44000)
    let events: [(UInt8, UInt8, UInt8)] = [
        (0x90, 69, 115), (0xb0, 10, 32), (0xb0, 91, 113), (0xb0, 1, 127),
        (0xb0, 11, 63), (0xb0, 10, 97), (0xb0, 93, 120), (0xb0, 7, 99)
    ]
    for (status, a, b) in events {
        reference.send([status, a, b, 0xa0, 69, 0])
        direct.send([status, a, b])
        prepared.send([status, a, b])
        #expect(live.send(status, a, b))
        let expected = reference.render(frames: 271)
        var buffer = [Float](repeating: .nan, count: expected.count)
        buffer.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(direct.render(frames: 271).elementsEqual(expected))
        #expect(prepared.render(frames: 271).elementsEqual(expected))
        #expect(buffer.elementsEqual(expected))
    }
}
