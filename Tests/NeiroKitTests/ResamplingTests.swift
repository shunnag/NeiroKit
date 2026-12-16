// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

@Test func transpositionRejectsFoldedHighFrequencies() throws {
    // At 44 kHz the fixture is an 8.8 kHz sine. Two octaves up would fold
    // 35.2 kHz back onto 8.8 kHz unless the resampler removes it.
    let synth = try Fixture.synth(Fixture.sf2(cycles: 20))
    synth.send([0x90, 69, 127])
    let base = peak(synth.render(frames: 2048))
    synth.reset()
    synth.send([0x90, 93, 127])
    _ = synth.render(frames: 192)
    let folded = peak(synth.render(frames: 2048))
    print("Stopband peak relative to the original sine:", folded / base)
    #expect(base > 0.1)
    #expect(folded < base * 0.005)
}

@Test func loopAtZeroRemainsPeriodicAcrossWraps() throws {
    let s = try Fixture.synth()
    s.send([0x90, 57, 127]) // 200 output frames per loop. Every other frame is interpolated.
    let pcm = s.render(frames: 800)
    let error = zip(pcm[400..<800], pcm[800..<1200]).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
    #expect(error < 0.000001)
    #expect(abs(frequency(pcm) - 220) < 1)
}

@Test func oneSampleLoopAndInvalidLoopBounds() throws {
    let short = Fixture.Zone(generators: Fixture.base + [(0, 25), (2, 25), (3, -74), (53, 0)])
    let s = try Fixture.synth(Fixture.sf2(zones: [short]))
    s.send([0x90, 93, 127])
    let pcm = s.render(frames: 512)
    #expect(peak(pcm) > 0.1)
    #expect(pcm.suffix(800).allSatisfy { abs($0 - pcm.last!) < 0.000001 })
    let invalid = Fixture.Zone(generators: Fixture.base + [(2, 40), (3, -65), (53, 0)])
    let oneShot = try Fixture.synth(Fixture.sf2(zones: [invalid]))
    oneShot.send([0x90, 69, 127])
    let single = oneShot.render(frames: 1024)
    #expect(peak(single) > 0.1)
    #expect(single.suffix(1500).allSatisfy { $0 == 0 })
    #expect(oneShot.activeVoices == 0)
}

@Test func releaseExitsOnlyLoopUntilRelease() throws {
    for mode in [1, 3] {
        let z = Fixture.Zone(generators: Fixture.base + [(3, -40), (54, mode), (53, 0)])
        let s = try Fixture.synth(Fixture.sf2(zones: [z]))
        s.send([0x90, 69, 127])
        _ = s.render(frames: 300)
        s.send([0x80, 69, 0])
        let pcm = s.render(frames: 180)
        if mode == 3 {
            #expect(s.activeVoices == 0)
            #expect(pcm.suffix(100).allSatisfy { $0 == 0 })
        } else {
            #expect(s.activeVoices == 1)
            #expect(peak(Array(pcm.suffix(100))) > 0.001)
        }
    }
}
