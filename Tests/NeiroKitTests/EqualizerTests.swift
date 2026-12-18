// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func eqSynth(_ profile: MIDIProfile, rate: Int = 44_000) throws -> Synthesizer {
    try Synthesizer(soundFont: Fixture.bank(), sampleRate: rate, polyphony: 16,
                    configuration: .init(profile: profile))
}

private func xgEQ(_ index: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.xg([2, 0x40, index, value])
}

private func gsEQ(_ index: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.gs([0x40, 2, index, value])
}

private func tone(_ key: UInt8 = 69, channel: UInt8 = 0) -> [UInt8] {
    [0xb0 | channel, 91, 0, 0x90 | channel, key, 110]
}

private func power(_ a: [Float]) -> Double {
    // Five complete cycles at 55 Hz and 40 at 440 Hz. Using a partial
    // period would count a shelf's phase shift as a change in gain.
    a.suffix(8000).reduce(0.0) { $0 + Double($1) * Double($1) }
}

@Test func xgPeakingGainRejectsUnknownAddressesAndRecallsFlat() throws {
    let s = try eqSynth(.xg)
    let initial = try s.snapshot()
    s.send(xgEQ(0, 5) + xgEQ(1, 77) + xgEQ(2, 3) + xgEQ(3, 0) + xgEQ(4, 2))
    s.send(xgEQ(8, 64) + xgEQ(12, 64) + xgEQ(16, 64) + xgEQ(18, 59) + xgEQ(21, 77))
    #expect(try s.snapshot() == initial)
    s.send(tone())
    let dry = s.render(frames: 8800)
    for gain in [-12, -6, 6, 12] {
        s.reset()
        s.send(xgEQ(10, 27) + xgEQ(9, UInt8(64 + gain)) + tone()) // 450 Hz, Q = 0.7
        let pcm = s.render(frames: 8800)
        #expect(pcm.firstIndex { $0 != 0 } == dry.firstIndex { $0 != 0 })
        let db = 10 * log10(power(pcm) / power(dry))
        #expect(abs(db - Double(gain)) < 0.05)
    }
    s.reset()
    for program: UInt8 in 1...4 {
        s.send(xgEQ(0, program))
        let preset = try s.snapshot()
        #expect(preset != initial)
        s.send(xgEQ(11, 120) + xgEQ(0, program))
        #expect(try s.snapshot() == preset)
        s.send(xgEQ(0, 0))
        #expect(try s.snapshot() == initial)
    }
}

@Test func gsShelfSelectsPartsAndPorts() throws {
    let s = try eqSynth(.sc88)
    let eq = gsEQ(0, 1) + gsEQ(1, 76)
    let bypass = Wire.gs([0x40, 0x41, 0x20, 0])
    s.send(tone(33))
    let dry = s.render(frames: 8800)
    s.reset()
    s.send(eq + bypass + tone(33))
    #expect(s.render(frames: 8800).elementsEqual(dry))
    s.reset()
    s.send(eq + bypass)
    s.send(tone(33), port: .b)
    let boost = s.render(frames: 8800)
    #expect(abs(10 * log10(power(boost) / power(dry)) - 12) < 0.05)
    s.reset()
    s.send(eq + Wire.gs([0x50, 0x41, 0x20, 0]))
    s.send(tone(33), port: .b)
    #expect(s.render(frames: 8800).elementsEqual(dry))
    s.reset()
    s.send(eq + Wire.gs([0x50, 0x41, 0x20, 0]) + tone(33))
    #expect(s.render(frames: 8800).elementsEqual(boost))
}

@Test func gsInsertionEQHasItsOwnRoutingSwitch() throws {
    let s = try eqSynth(.sc88Pro)
    let dryGate = Wire.gs([0x40, 3, 0, 1, 0x56]) + Wire.gs([0x40, 3, 0x12, 0]) +
        Wire.gs([0x40, 3, 0x17, 0]) + Wire.gs([0x40, 0x41, 0x22, 1])
    s.send(dryGate + tone(33))
    let dry = s.render(frames: 8800)
    s.reset()
    s.send(dryGate + gsEQ(1, 52) + Wire.gs([0x40, 3, 0x1f, 0]) + tone(33))
    #expect(s.render(frames: 8800).elementsEqual(dry))
    s.reset()
    s.send(dryGate + gsEQ(1, 52) + Wire.gs([0x40, 0x41, 0x20, 0]))
    let saved = try s.snapshot()
    let other = try eqSynth(.sc88Pro)
    try other.restore(saved)
    s.send(tone(33))
    other.send(tone(33))
    let cut = s.render(frames: 8800)
    #expect(cut.elementsEqual(other.render(frames: 8800)))
    #expect(power(cut) < power(dry) * 0.08)
}

@Test func eqIgnoredByIncompatibleProfilesAndDualMode() throws {
    let gs = gsEQ(1, 75) + Wire.gs([0x40, 0x41, 0x20, 0])
    for p in [MIDIProfile.gm, .sc55, .xgLite, .mt32] {
        let s = try eqSynth(p)
        let saved = try s.snapshot()
        s.send(gs + xgEQ(0, 1))
        #expect(try s.snapshot() == saved)
    }
    let s = try eqSynth(.sc88Pro)
    s.send(Wire.gs([0, 0, 127, 1]))
    let dual = try s.snapshot()
    s.send(gs)
    s.send(gs, port: .b)
    #expect(try s.snapshot() == dual)
    s.send(Wire.xgOn)
    let xg = try s.snapshot()
    s.send(gs)
    #expect(try s.snapshot() == xg)
}

@Test func eqSnapshotsContainControlsButNoSignalHistory() throws {
    for p in [MIDIProfile.xg, .sc88Pro] {
        let eq = p == .xg ?
            xgEQ(0, 3) + xgEQ(2, 4) + xgEQ(3, 120) + xgEQ(4, 1) + xgEQ(18, 58) + xgEQ(17, 76) :
            gsEQ(3, 76) + gsEQ(2, 1) + gsEQ(1, 52)
        let source = try eqSynth(p)
        source.send(eq)
        let saved = try source.snapshot()
        #expect(saved[0] == 2)
        source.send(tone())
        _ = source.render(frames: 5432)
        try source.restore(saved)
        #expect(source.render(frames: 128).allSatisfy { $0 == 0 })
        for rate in [8000, 48000, 192000] {
            let a = try eqSynth(p, rate: rate), b = try eqSynth(p, rate: rate)
            try a.restore(saved)
            b.send(eq)
            #expect(try a.snapshot() == saved)
            a.send(tone())
            b.send(tone())
            let full = b.render(frames: 8192)
            let split = [7, 91, 13, 64, 1, 4100, 3916].flatMap { a.render(frames: $0) }
            #expect(full.elementsEqual(split))
            #expect(full.allSatisfy { $0.isFinite })
            a.send([0xb0, 120, 0])
            #expect(a.render(frames: 96).allSatisfy { $0 == 0 })
        }
    }
}

@Test func quietEqualizersStopWithoutTruncatingLongRingingOrChangingTheNextAttack() throws {
    for p in [MIDIProfile.xg, .sc88Pro] {
        let eq = p == .xg ? xgEQ(0, 3) : gsEQ(1, 76) + gsEQ(3, 56)
        let a = try eqSynth(p, rate: 48_000), b = try eqSynth(p, rate: 48_000)
        for s in [a, b] {
            s.send(eq + tone())
            _ = s.render(frames: 4800)
            s.send([0x80, 69, 0])
        }
        let tail = a.render(frames: 96_000)
        let split = [31, 196, 1537, 47_417, 46_819].flatMap { b.render(frames: $0) }
        #expect(tail.elementsEqual(split))
        #expect(peak(tail) > 0)
        #expect(tail.suffix(4096).allSatisfy { $0 == 0 })
        a.send(tone())
        b.send(tone())
        #expect(a.render(frames: 1000).elementsEqual(b.render(frames: 1000)))
    }

    // A 32 Hz peak with Q = 12 can ring long after the last sample.
    let slow = try eqSynth(.xg, rate: 48_000)
    slow.send(xgEQ(1, 76) + xgEQ(2, 4) + xgEQ(3, 120) + xgEQ(4, 1) + tone(33))
    _ = slow.render(frames: 4301)
    slow.send([0x80, 33, 0])
    _ = slow.render(frames: 96_000)
    #expect(slow.activeVoices == 0)
    #expect(peak(slow.render(frames: 4800)) > 0)
}
