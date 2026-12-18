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

@Test func sf2FilterFollowsConvexAttackAndReleasesFromItsCurrentCutoff() throws {
    let reference = try sweep(0)
    let filtered = try sweep(0, filter: -7800)
    func verify(_ x: [Float], _ y: [Float], frame: Int, envelope: Double) {
        // The fixture is a 440 Hz tone. Compare four complete cycles with
        // the magnitude of a two-pole Butterworth filter, Q = 1/sqrt(2).
        var dry = 0.0, wet = 0.0
        for i in (frame - 200)..<(frame + 200) {
            dry += Double(x[i * 2] * x[i * 2])
            wet += Double(y[i * 2] * y[i * 2])
        }
        let cutoff = 440 * exp2((13500 - 7800 * envelope - 6900) / 1200)
        let ratio = tan(.pi * 440 / 44000) / tan(.pi * cutoff / 44000)
        let magnitude = 1 / sqrt(1 + pow(ratio, 4))
        #expect(dry > 0)
        #expect(abs(sqrt(wet / dry) - magnitude) < 0.02)
    }
    let x = reference.render(frames: 22000)
    let y = filtered.render(frames: 22000)
    for i in [4400, 11000, 19800] {
        verify(x, y, frame: i, envelope: 1 + (40.0 / 96) * log10(Double(i) / 44000))
    }
    reference.send([0x80, 69, 0])
    filtered.send([0x80, 69, 0])
    let a = reference.render(frames: 11000)
    let b = filtered.render(frames: 11000)
    let start = 1 + (40.0 / 96) * log10(0.5)
    for i in [1100, 4400, 8800] {
        verify(a, b, frame: i, envelope: start * (1 - Double(i) / 44000))
    }
}
