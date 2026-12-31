// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

// Two opposite test waves cancel only when their sample positions agree.
// SF2 generator 33 controls the start of the volume attack.
private func layer(_ delay: Int, _ sample: Int, loop: Int = 1,
                   modulation: [Fixture.Generator] = []) -> Fixture.Zone {
    .init(generators: modulation + [
        (33, delay), (34, -32768), (35, -32768), (38, -7200), (54, loop), (53, sample)
    ])
}

private func struck(_ zones: [Fixture.Zone], rate: Int, key: UInt8 = 69) throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(opposed: true, zones: zones))
    let synth = try Synthesizer(soundFont: bank, sampleRate: rate)
    synth.send([0xb0, 91, 0, 93, 0, 0x90, key, 115])
    return synth
}

private func frames(_ time: Int, _ rate: Int) -> Int {
    time == -32768 ? 0 : Int((Double(rate) * exp2(Double(time) / 1200)).rounded())
}

@Test func delayedLayersShareTheirWavePositionAtEveryRate() throws {
    for rate in [8_000, 44_100, 48_000, 96_000, 384_000] {
        for (first, second) in [(-12000, -11500), (-12000, -8196), (-9600, -7973)] {
            let s = try struck([layer(first, 0), layer(second, 1)], rate: rate)
            let lead = frames(first, rate), later = frames(second, rate)
            let prefix = s.render(frames: later)
            #expect(prefix.prefix(lead * 2).allSatisfy { $0 == 0 })
            #expect(peak(prefix) > 0.001)
            let after = s.render(frames: 1024)
            #expect(peak(Array(after.suffix(512))) < 1e-6)
            #expect(s.activeVoices == 2)
        }
    }
}

@Test func explicitInstantLayersSetTheCommonStartRegardlessOfZoneOrder() throws {
    for later in [-12000, -8400] {
        let zones = [layer(-32768, 0), layer(later, 1)]
        for order in [zones, Array(zones.reversed())] {
            let s = try struck(order, rate: 48_000, key: 72)
            let prefix = s.render(frames: frames(later, 48_000))
            #expect(peak(prefix) > 0.001)
            #expect(peak(Array(s.render(frames: 2048).suffix(1024))) < 1e-6)
            #expect(s.activeVoices == 2)
        }
    }
}

@Test func aDelayedOneShotCanEndBeforeItsEnvelopeOpens() throws {
    for rate in [44_100, 48_000, 96_000] {
        for seek in [false, true] {
            let s = try struck([layer(-7200, 0, loop: 0)], rate: rate)
            let n = frames(-7800, rate)
            if seek { s.advance(frames: n) }
            else { #expect(peak(s.render(frames: n)) == 0) }
            #expect(s.activeVoices == 0)
            #expect(peak(s.render(frames: rate / 20)) == 0)
        }
        let short = try struck([layer(-12000, 0, loop: 0)], rate: rate, key: 96)
        let lead = frames(-12000, rate)
        #expect(peak(short.render(frames: lead)) == 0)
        #expect(peak(short.render(frames: 1024)) > 0.01)
        #expect(short.activeVoices == 0)
    }
}

@Test func pitchChangesWhileSilentRespectTheLayerClock() throws {
    let routes: [Fixture.Generator] = [
        (5, -85), (6, 36), (7, 401), (21, -12000), (22, 1730), (23, -12000),
        (24, 2048), (25, -8400), (26, -7200), (27, -12000), (28, -6800), (29, 436)
    ]
    for rate in [44_100, 48_000, 96_000] {
        let s = try struck([layer(-12000, 0, modulation: routes),
                            layer(-3600, 1, modulation: routes)], rate: rate, key: 73)
        let lead = frames(-3600, rate)
        let steps = [51, 73, 1, 15, 251, 47, 21, 5]
        for n in steps {
            _ = s.render(frames: n)
            s.send([0xe0, UInt8(n % 128), UInt8(n % 89 + 10)])
        }
        let before = s.render(frames: lead - steps.reduce(0, +))
        #expect(peak(before) > 0.01)
        let after = s.render(frames: 2048)
        #expect(peak(Array(after.suffix(1024))) < 1e-6)
        #expect(s.activeVoices == 2)
    }
}

@Test func seekingAndSplittingDuringEnvelopeDelayKeepLoopPhase() throws {
    for rate in [8_000, 48_000, 96_000] {
        for loop in [1, 3] {
            let zone = layer(-6000, 0, loop: loop, modulation: [(7, 230), (25, -9600), (26, -7800)])
            let ref = try struck([zone], rate: rate, key: 70)
            let seek = try struck([zone], rate: rate, key: 70)
            let split = try struck([zone], rate: rate, key: 70)
            let delay = frames(-6000, rate)
            let total = delay + 2000
            let expected = ref.render(frames: total)
            let skip = delay - 6
            seek.advance(frames: skip)
            let wave = seek.render(frames: total - skip)
            #expect(peak(wave) > 0.01)
            #expect(wave.suffix(1024).elementsEqual(expected.suffix(1024)))
            var partial: [Float] = []
            while partial.count < total * 2 { partial += split.render(frames: 1) }
            #expect(partial.elementsEqual(expected))
        }
    }
}

@Test func aLaterInstantStrikeCannotMoveAnOlderDelayedLayer() throws {
    // The second strike has both a delayed layer and an immediate one.
    // Compare their sum with two independent synths at the same times.
    let first = layer(-6600, 0, modulation: [(44, 90 << 8)])
    let late = layer(-7200, 0, modulation: [(44, 127 << 8 | 91)])
    let now = layer(-32768, 1, modulation: [(44, 127 << 8 | 91)])
    let bank = try Fixture.bank(Fixture.sf2(zones: [first, late, now]))
    func sample(_ first: Bool, _ second: Bool) throws -> [Float] {
        let s = try Synthesizer(soundFont: bank, sampleRate: 48_000)
        s.send([0xb0, 91, 0, 93, 0])
        if first { s.send([0x90, 69, 90]) }
        _ = s.render(frames: 9)
        if second { s.send([0x90, 69, 110]) }
        let audio = s.render(frames: 2048)
        #expect(s.activeVoices == (first ? 1 : 0) + (second ? 2 : 0))
        return audio
    }
    let a = try sample(true, false), b = try sample(false, true), both = try sample(true, true)
    #expect(peak(a) > 0.001 && peak(b) > 0.001)
    let ref = zip(a, b).map(+)
    #expect(zip(ref, both).allSatisfy { abs($0 - $1) < 1e-6 })
}

@Test func noteOffDuringADelayedAttackCannotReviveItsSample() throws {
    for key: UInt8 in [27, 69, 98] {
        let s = try struck([layer(-6000, 0, loop: 3)], rate: 48_000, key: key)
        #expect(peak(s.render(frames: 603)) == 0)
        #expect(s.activeVoices == 1)
        s.send([0x80, key, 0])
        #expect(peak(s.render(frames: 2048)) == 0)
        #expect(s.activeVoices == 0)
    }
}
