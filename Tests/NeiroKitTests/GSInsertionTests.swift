// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func impulseSynth(_ profile: MIDIProfile = .sc88Pro, rate: Int = 44_000) throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(zones: [
        .init(generators: [(33, -32768), (34, -32768), (53, 0)])
    ]))
    return try Synthesizer(soundFont: bank, sampleRate: rate, configuration: .init(profile: profile))
}

private func efx(_ id: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.gs([0x40, 3, id, value])
}

private let assign = Wire.gs([0x40, 0x41, 0x22, 1])
private let selectGate = Wire.gs([0x40, 3, 0, 1, 0x56])
private let note: [UInt8] = [0x90, 69, 121]

private func gate(_ shape: UInt8, delay: UInt8 = 60, length: UInt8 = 19) -> [UInt8] {
    // 100% wet, unity EQ, no downstream sends. The burst is 100 frames.
    var stream = assign + selectGate
    for (id, value): (UInt8, UInt8) in [(3, shape), (4, delay), (5, length),
        (0x12, 127), (0x13, 64), (0x14, 64), (0x16, 127), (0x17, 0)] {
        stream += efx(id, value)
    }
    return stream
}

private func power(_ pcm: [Float], _ channel: Int, _ frames: Range<Int>) -> Double {
    frames.reduce(0) { sum, i in
        let x = Double(pcm[i * 2 + channel])
        return sum + x*x
    }
}

@Test func gsGateTimingShapeAndSweep() throws {
    for shape: UInt8 in 0...3 {
        let s = try impulseSynth()
        s.send(gate(shape) + note)
        let pcm = s.render(frames: 6000)
        #expect(pcm.allSatisfy { $0.isFinite })
        #expect(pcm.prefix(440*2).allSatisfy { $0 == 0 })
        #expect(pcm.suffix((6000-440-4400-100)*2).allSatisfy { $0 == 0 })
        let a = power(pcm, 0, 440..<2440), b = power(pcm, 1, 440..<2440)
        let c = power(pcm, 0, 2840..<4840), d = power(pcm, 1, 2840..<4840)
        #expect(min(a, b, c, d) > 0)
        switch shape {
        case 0: #expect(a+b < 2*(c+d) && c+d < 2*(a+b))
        case 1: #expect(c+d > 2*(a+b))
        case 2: #expect(b > 2*a && c > 2*d)
        default: #expect(a > 2*b && d > 2*c)
        }
    }
}

@Test func gsGateSelectsPartsAndUsesItsOwnSends() throws {
    let s = try impulseSynth()
    let dry = try impulseSynth()
    let bypass: [UInt8] = [0xb1, 91, 0, 0x91, 69, 121]
    s.send(gate(0) + bypass)
    dry.send(bypass)
    #expect(s.render(frames: 6100).elementsEqual(dry.render(frames: 6100)))

    let loud: [UInt8] = [0xb0, 91, 127, 93, 127, 94, 127]
    let quiet: [UInt8] = [0xb0, 91, 0, 93, 0, 94, 0]
    s.reset()
    dry.reset()
    s.send(gate(1) + loud + note)
    dry.send(gate(1) + quiet + note)
    #expect(s.render(frames: 22_000).elementsEqual(dry.render(frames: 22_000)))
    s.send(efx(0x17, 127) + note)
    _ = s.render(frames: 5000)
    #expect(peak(s.render(frames: 9000)) > 0.00001)
}

@Test func gsGateRejectsBadMessagesAndResets() throws {
    let s = try impulseSynth()
    let plain = try s.snapshot()
    var bad = selectGate
    bad[bad.count-2] ^= 1
    s.send(bad + efx(0, 1) + efx(3, 1) + Wire.gs([0x40, 0x41, 0x22, 2]))
    #expect(try s.snapshot() == plain)
    s.send(gate(0))
    let good = try s.snapshot()
    s.send(efx(3, 4) + efx(5, 100) + efx(0x13, 51) + efx(0x14, 77))
    #expect(try s.snapshot() == good)
    s.send(note)
    _ = s.render(frames: 200)
    s.send(Wire.gsReset)
    #expect(s.render(frames: 6000).allSatisfy { $0 == 0 })
    s.reset()
    #expect(try s.snapshot() == plain)
    s.send(gate(2) + Wire.gs([0x40, 3, 0, 0, 0]) + note)
    #expect(peak(s.render(frames: 100)) > 0)
    for profile: MIDIProfile in [.gm, .sc55, .sc55Map, .sc88, .xg, .mt32] {
        let other = try impulseSynth(profile)
        let before = try other.snapshot()
        other.send(gate(3))
        #expect(try other.snapshot() == before)
    }
}

@Test func gsGateSettingSurvivesRateChangeButHistoryDoesNot() throws {
    let source = try impulseSynth(.automatic)
    let plain = try source.snapshot()
    source.send(gate(3) + note)
    _ = source.render(frames: 330)
    let saved = try source.snapshot()
    #expect(saved[0] == 2 && plain[0] == 1)
    for rate in [8000, 44100, 48000, 96000, 192000] {
        let restored = try impulseSynth(.automatic, rate: rate)
        try restored.restore(saved)
        #expect(try restored.snapshot() == saved)
        #expect(restored.render(frames: rate/5).allSatisfy { $0 == 0 })
        let control = try impulseSynth(.automatic, rate: rate)
        control.send(gate(3) + note)
        restored.send(note)
        let expected = control.render(frames: rate/5)
        #expect(expected.prefix((rate/100)*2).allSatisfy { $0 == 0 })
        #expect(peak(expected) > 0)
        var test = [Float]()
        while test.count < expected.count {
            test += restored.render(frames: min(31, (expected.count - test.count)/2))
        }
        #expect(test.elementsEqual(expected))
        try restored.restore(plain)
        #expect(try restored.snapshot() == plain)
    }
}

@Test func gsGateDoesNotLeakAcrossPortsOrXGChanges() throws {
    let s = try impulseSynth()
    let mode2 = Wire.gs([0, 0, 0x7f, 1])
    s.send(mode2 + gate(0) + note)
    s.send(gate(0), port: .b)
    let dual = try s.snapshot()
    #expect(peak(s.render(frames: 100)) == 0)
    s.send(note, port: .b)
    #expect(peak(s.render(frames: 100)) > 0.01)
    try s.restore(dual)
    s.send(Wire.xgOn)
    #expect(s.render(frames: 8000).allSatisfy { $0 == 0 })
    s.send(Wire.xg([2, 1, 0x40, 8, 0]) + Wire.xg([2, 1, 0x5b, 0]) + note)
    _ = s.render(frames: 2000)
    s.send(Wire.gsReset + gate(3))
    #expect(s.render(frames: 40_000).allSatisfy { $0 == 0 })
}

@Test func gsGateExtremesAndAdvanceStayBounded() throws {
    for rate in [8000, 48000, 192000] {
        let s = try impulseSynth(rate: rate)
        s.send(gate(0, delay: 127, length: 99) + efx(0x13, 76) + efx(0x14, 52) + note)
        #expect(s.render(frames: rate/10).allSatisfy { $0 == 0 })
        let tail = s.render(frames: rate/2)
        #expect(peak(tail) > 0.001)
        #expect(tail.allSatisfy { $0.isFinite })
        s.send(note)
        _ = s.render(frames: rate/20)
        s.advance(frames: 2048)
        #expect(s.render(frames: rate).allSatisfy { $0 == 0 })
    }
}
