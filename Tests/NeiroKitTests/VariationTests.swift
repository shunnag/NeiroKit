// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func burstSynth() throws -> Synthesizer {
    try Fixture.synth(Fixture.sf2(zones: [
        .init(generators: [(33, -32768), (34, -32768), (53, 0)])
    ]))
}

private func variation(_ type: UInt8, _ params: [Int: Int], part: UInt8? = nil) -> [UInt8] {
    var bytes = Wire.xgOn + Wire.xg([2, 1, 0x40, type, 0])
    for id in params.keys.sorted() {
        let n = params[id]!
        bytes += Wire.xg([2, 1, UInt8(0x40 + 2 * id), UInt8(n >> 7), UInt8(n & 127)])
    }
    if let part { bytes += Wire.xg([2, 1, 0x5b, part]) }
    else { bytes += Wire.xg([2, 1, 0x5a, 1]) }
    return bytes
}

private let hit: [UInt8] = [0xb0, 91, 0, 94, 127, 0x90, 69, 127]

@Test func stereoDelayAndEchoUseDifferentParameterPairs() throws {
    let s = try burstSynth()
    for (type, parameters): (UInt8, [Int: Int]) in [
        (5, [1: 100, 2: 200, 6: 0]),
        (6, [1: 100, 2: 200]),
        (7, [1: 100, 2: 64, 3: 200, 4: 64, 8: 0])
    ] {
        s.send(variation(type, parameters) + hit)
        _ = s.render(frames: 100)
        #expect(peak(s.render(frames: 340)) == 0)
        let at10ms = s.render(frames: 100)
        #expect(peak(at10ms) > 0.01 && peak(at10ms, channel: 1) == 0)
        _ = s.render(frames: 340)
        let at20ms = s.render(frames: 100)
        #expect(peak(at20ms) == 0 && peak(at20ms, channel: 1) > 0.01)
    }
}

@Test func crossDelayAlternatesSpeakersAndClearsOnProgramChange() throws {
    let s = try burstSynth()
    let setup = variation(8, [1: 100, 2: 200, 3: 112, 4: 0]) + hit
    s.send(setup)
    _ = s.render(frames: 440)
    let first = s.render(frames: 100)
    #expect(peak(first) == 0 && peak(first, channel: 1) > 0.01)
    _ = s.render(frames: 780)
    let second = s.render(frames: 100)
    #expect(peak(second) > 0.01 && peak(second, channel: 1) == 0)
    #expect(peak(second) < peak(first, channel: 1))
    s.send(Wire.xg([2, 1, 0x40, 5, 0]) + Wire.xg([2, 1, 0x40, 8, 0]))
    let quiet = s.render(frames: 20000)
    #expect(quiet.allSatisfy { $0 == 0 })
}

@Test func insertionSelectsOnlyOnePartAndIgnoresCC94() throws {
    let s = try burstSynth()
    let setup = variation(6, [1: 100, 2: 100, 10: 127], part: 16)
    s.send(setup)
    s.send(hit)
    #expect(peak(s.render(frames: 100)) > 0.01)
    #expect(peak(s.render(frames: 500)) == 0)
    // B1 alone is fully wet, even at send level zero.
    s.send([0xb0, 91, 0, 94, 0, 0x90, 69, 127], port: .b)
    #expect(peak(s.render(frames: 440)) == 0)
    #expect(peak(s.render(frames: 100)) > 0.01)

    s.send(setup + Wire.xg([2, 1, 0x54, 0, 1]))
    s.send(hit, port: .b)
    #expect(peak(s.render(frames: 100)) > 0.01)
    #expect(peak(s.render(frames: 500)) == 0)
    s.send(setup + Wire.xg([2, 1, 0x40, 0x7f, 0]))
    s.send(hit, port: .b)
    #expect(peak(s.render(frames: 100)) > 0.01) // Unsupported types are bypassed.
}

@Test func variationTapsAreIndependentOfRenderChunking() throws {
    let s = try burstSynth()
    let setup = variation(7, [1: 31, 2: 100, 3: 43, 4: 105, 6: 97, 7: 77]) + hit
    s.send(setup)
    let full = s.render(frames: 44000)
    s.send(setup)
    let split = [17, 1, 62, 64, 191, 23040, 20625].flatMap { s.render(frames: $0) }
    #expect(full.elementsEqual(split))
}
