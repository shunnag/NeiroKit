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
            let expected = 440 * exp2(max(0, start - x) * Double(amount) / 1200)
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
        verify(a, b, frame: i, envelope: max(0, start - Double(i) / 44000))
    }
}

@Test func heldModulationResumesAtReleaseAndTracksVibratoWithoutRoundingChanges() throws {
    // Re-sending the central pitch bend on each scheduled control tick
    // forces reevaluation without changing the instrument's pitch. This
    // catches a stale sustain value even if it survives every block size.
    for rate in [44_100, 96_000] {
        for (pitch, cutoff) in [(0, 2800), (703, 0), (-521, 3700)] {
            let gen: [Fixture.Generator] = [
                (7, pitch), (8, 8373), (9, 53), (11, cutoff), (23, -32768),
                (25, -32768), (26, -10_000), (27, -32768), (28, -9_200), (29, 317),
                (30, -7_500), (33, -32768), (34, -32768), (38, -5_600), (54, 1), (53, 0)
            ]
            let bank = try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3,
                                                      zones: [.init(generators: gen)]))
            let raw = try Synthesizer(soundFont: bank, sampleRate: rate)
            let ready = try bank.preparing([.init(bank: 0, program: 0)])
            let cached = try Synthesizer(soundFont: ready, sampleRate: rate)
            var frame = 0
            func play(_ bytes: [UInt8], _ frames: Int) {
                raw.send(bytes)
                cached.send(bytes)
                let expected = cached.render(frames: frames)
                var actual: [Float] = []
                while actual.count < 2 * frames {
                    if frame % 16 == 0 { raw.send([0xe0, 0, 64]) }
                    let count = min(16 - frame % 16, frames - actual.count / 2)
                    actual += raw.render(frames: count)
                    frame += count
                }
                #expect(expected.elementsEqual(actual))
            }
            play([0x90, 64, 109], 971)
            play([0xb0, 1, 86], 823)
            play([0xd0, 72], 335)
            play([0xb0, 64, 127, 11, 91, 0x80, 64, 0], 207)
            play([0xb0, 1, 0, 0xd0, 0], 405)
            play([0xb0, 64, 0], rate / 20)
            #expect(cached.activeVoices == 0)
        }
    }
}

// A one-second modulation release describes the slope from 100% to 0%.
// The volume release remains independent and keeps the oscillator audible.
@Test func sf2ModulationReleaseUsesFullScaleTimeAtPartialSustain() throws {
    for sustain in [250, 500, 750] {
        let g: [Fixture.Generator] = [
            (7, 1200), (25, -32768), (26, -32768), (27, -32768), (28, -32768),
            (29, sustain), (30, 0), (33, -32768), (34, -32768), (38, 1200), (54, 1), (53, 0)
        ]
        let sf = Fixture.sf2(zones: [.init(generators: g)])
        let held = 1 - Double(sustain) / 1000
        for rate in [44_000, 96_000] {
            let bank = try Fixture.bank(sf)
            func begin() throws -> Synthesizer {
                let s = try Synthesizer(soundFont: bank, sampleRate: rate)
                s.send([0xb0, 91, 0, 93, 0, 0x90, 69, 127])
                _ = s.render(frames: 513)
                s.send([0x80, 69, 0])
                return s
            }
            let whole = try begin()
            let split = try begin()
            let count = rate * 9 / 10
            let audio = whole.render(frames: count)
            var pieces = [Float]()
            var frames = 0
            while frames < count {
                let n = min(count - frames, [1, 7, 16, 63, 128, 257][frames % 6])
                pieces += split.render(frames: n)
                frames += n
            }
            #expect(audio.elementsEqual(pieces))
            for dt in [0.10, held / 2, held + 0.07] {
                let frame = Int((dt * Double(rate)).rounded())
                let radius = rate / 50
                let window = Array(audio[(frame - radius) * 2..<(frame + radius) * 2])
                let expected = 440 * exp2(max(held - dt, 0))
                #expect(abs(frequency(window, rate: rate) - expected) < 2.5)
                #expect(peak(window) > 0)
            }
        }
    }
}
