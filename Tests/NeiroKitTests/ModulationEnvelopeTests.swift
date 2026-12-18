// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func sweep(_ pitch: Int, attack: Int = 0, filter: Int = 0) throws -> Synthesizer {
    let env: [Fixture.Generator] = [(7,pitch), (11,filter), (25,-32768), (26,attack), (27,0),
                                    (30,0),(33,-32768),(34,-32768),(38,0),(54,1),(53,0)]
    let zone = Fixture.Zone(generators: env)
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    s.send([0xb0,91,0,93,0,0x90,69,127])
    return s
}

private func pitchAt(_ samples: [Float], _ center: Int) -> Double {
    let start = 2 * (center - 880), end = 2 * (center + 880)
    return frequency(Array(samples[start..<end]))
}

@Test func sf2ModulationUsesConvexAttackAndLinearReleaseInCents() throws {
    for amount in [1200,-1200] {
        let s = try sweep(amount)
        let sound = s.render(frames: 22000)
        for frame in [4400,11000,19800] {
            let x = Double(frame) / 44000
            let envelope = 1 + (40.0 / 96) * log10(x)
            let expected = 440 * exp2(envelope * Double(amount) / 1200)
            #expect(abs(pitchAt(sound,frame) - expected) < 3)
        }
        s.send([0x80,69,0])
        let tail = s.render(frames: 25000)
        for frame in [1100,11000,22000] {
            let x = Double(frame) / 44000
            let start = 1 + (40.0 / 96) * log10(0.5)
            let expected = 440 * exp2(start * (1 - x) * Double(amount) / 1200)
            #expect(abs(pitchAt(tail,frame) - expected) < 3)
        }
    }
}

@Test func sf2ModulationKeepsControlTicksAcrossBufferBoundaries() throws {
    let a = try sweep(1200, attack: 3786, filter: -5000)
    let b = try sweep(1200, attack: 3786, filter: -5000)
    let sound = a.render(frames: 24013)
    var split: [Float] = []
    for frames in [1,12,15,16,17,211,4097,19644] { split += b.render(frames: frames) }
    #expect(split.elementsEqual(sound))
    #expect(peak(sound) > 0)
    let instant = try sweep(1200, attack: -32768)
    #expect(abs(frequency(instant.render(frames: 4096)) - 880) < 1)
}
