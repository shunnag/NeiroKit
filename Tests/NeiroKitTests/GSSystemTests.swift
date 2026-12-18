// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func gsBurst(_ profile: MIDIProfile = .sc88Pro, rate: Int = 44_000) throws -> Synthesizer {
    let burst = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    return try Synthesizer(soundFont: Fixture.bank(burst), sampleRate: rate, polyphony: 8,
                           configuration: .init(profile: profile))
}

private func edit(_ address: UInt8, _ value: UInt8, remote: Bool = false) -> [UInt8] {
    Wire.gs([remote ? 0x50 : 0x40, 1, address, value])
}

private func impulse(_ send: UInt8, _ key: UInt8 = 69) -> [UInt8] {
    [0xb0, 91, 0, 93, 0, 94, 0, send, 127, 0x90, key, 127]
}

@Test func gsReturnPreDelayMovesOnlyTheWetSamplesAtEachRate() throws {
    for rate in [8_000, 44_100, 48_000, 96_000, 384_000] {
        let s = try gsBurst(rate: rate)
        let dry = rate / 100
        let frames = rate / 8
        s.send(impulse(91))
        let start = s.render(frames: dry)
        let wet = s.render(frames: frames)
        #expect(peak(wet) > 0.001)
        for ms: UInt8 in [1, 32, 127] {
            s.reset()
            s.send(edit(0x37, ms) + impulse(91))
            #expect(s.render(frames: dry) == start)
            let delay = Int((Double(ms) * Double(rate) / 1000).rounded())
            #expect(peak(s.render(frames: delay)) == 0)
            #expect(s.render(frames: frames) == wet)
        }
    }
}

@Test func gsReturnPreFiltersDarkenOnlyTheSelectedInput() throws {
    let s = try gsBurst()
    for (address, cc): (UInt8, UInt8) in [(0x32, 91), (0x39, 93), (0x51, 94)] {
        func get(_ field: UInt8, _ n: UInt8) -> [Float] {
            s.reset()
            s.send(edit(field, n) + impulse(cc, 105))
            return s.render(frames: 17_000)
        }
        let reference = get(address, 0)
        func power(_ audio: [Float]) -> Double {
            audio.dropFirst(200).reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        var prior = power(reference)
        #expect(prior > 0)
        for n: UInt8 in 1...7 {
            let audio = get(address, n)
            let energy = power(audio)
            #expect(audio.prefix(200) == reference.prefix(200))
            #expect(energy > 0 && energy < prior)
            prior = energy
        }
        #expect(get(address, 8) == reference)
        #expect(get(address == 0x32 ? 0x51 : 0x32, 7) == reference)
    }
}

@Test func gsReturnDelayCharactersRepeatAndPanIndependentlyOfCC94() throws {
    let s = try gsBurst()
    // The shortest interval is ten milliseconds in NeiroKit.
    for character: UInt8 in [6, 7] {
        func echoes(_ fb: UInt8) -> [Float] {
            s.reset()
            s.send(edit(0x31, character) + edit(0x34, 0) + edit(0x35, fb))
            s.send(edit(0x58, 0) + impulse(91))
            return s.render(frames: 2000)
        }
        let once = echoes(0), repeated = echoes(96)
        func energy(_ x: [Float], _ repeatIndex: Int, _ channel: Int) -> Float {
            let start = 440 * repeatIndex * 2 + channel
            return stride(from: start, to: start + 200, by: 2).reduce(0) { max($0, abs(x[$1])) }
        }
        #expect(once.prefix(880) == repeated.prefix(880))
        #expect(energy(once, 1, 0) > 0.001)
        #expect(energy(once, 2, 0) + energy(once, 2, 1) == 0)
        #expect(energy(repeated, 2, 1) > 0 && energy(repeated, 3, 0) > 0)
        #expect(energy(repeated, 3, 0) < energy(repeated, 1, 0))
        if character == 6 {
            for i in 1...4 { #expect(energy(repeated, i, 0) == energy(repeated, i, 1)) }
        } else {
            for i in 1...4 { #expect(energy(repeated, i, i % 2) == 0) }
        }
    }
    s.reset()
    s.send(edit(0x30, 7) + edit(0x33, 0) + edit(0x52, 45) + impulse(94))
    _ = s.render(frames: 440)
    #expect(peak(s.render(frames: 100)) > 0.01)
}

@Test func gsReturnMacrosRecallTheirOwnParametersAndIgnoreOutOfRangeValues() throws {
    let s = try gsBurst()
    let none = try s.snapshot()
    for field: UInt8 in [0x30, 0x31, 0x32, 0x38, 0x39, 0x50, 0x51] {
        s.send(edit(field, field == 0x50 ? 10 : 8))
        s.send(edit(field, 127))
    }
    #expect(try s.snapshot() == none)

    for (macro, send, limit, fields): (UInt8, UInt8, Int, [UInt8]) in [
        (0x30, 91, 8, [0x31, 0x32, 0x33, 0x34, 0x35, 0x37]),
        (0x38, 93, 8, Array(0x39...0x40)),
        (0x50, 94, 10, Array(0x51...0x5a))
    ] {
        var programs = Set<[Float]>()
        for i in 0..<limit {
            let select = edit(macro, UInt8(i))
            s.reset()
            s.send(select)
            let saved = try s.snapshot()
            for field in fields { s.send(edit(field, 3)) }
            #expect(try s.snapshot() != saved)
            s.send(select)
            #expect(try s.snapshot() == saved)
            s.send(impulse(send))
            _ = s.render(frames: 100)
            let output = s.render(frames: 32_000)
            #expect(peak(output) > 0.001)
            programs.insert(output)
        }
        #expect(programs.count == limit)
    }
}

@Test func gsReturnCharacterPreservesLevelAndFeedbackAffectsOnlyEchoes() throws {
    let s = try gsBurst()
    s.send(edit(0x32, 5) + edit(0x37, 32) + edit(0x33, 0))
    let before = try s.snapshot()
    s.send(edit(0x31, 6) + edit(0x31, 4))
    #expect(try s.snapshot() == before)
    s.send(edit(0x31, 6) + impulse(91))
    _ = s.render(frames: 110)
    #expect(peak(s.render(frames: 32_000)) == 0)
    s.reset()
    s.send(edit(0x35, 120) + impulse(91))
    let unused = s.render(frames: 10_000)
    s.reset()
    s.send(impulse(91))
    #expect(s.render(frames: 10_000) == unused)
}

@Test func gsReturnProfileAndPortLimits() throws {
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro, .xg, .xgLite, .mt32] {
        let s = try gsBurst(profile)
        let initial = try s.snapshot()
        let supports88 = [.sc55Map, .sc88, .sc88Pro].contains(profile)
        for address: UInt8 in [0x37, 0x40, 0x50, 0x51, 0x52, 0x59] {
            s.reset()
            s.send(edit(address, 4))
            #expect(try (s.snapshot() != initial) == supports88)
        }
        s.reset()
        s.send(edit(0x32, 5))
        #expect(try (s.snapshot() != initial) == (supports88 || profile == .sc55))
    }

    let s = try gsBurst()
    s.send(Wire.gs([0, 0, 127, 1]))
    let initial = try s.snapshot()
    for address: UInt8 in [0x37, 0x40, 0x50, 0x51, 0x52, 0x59] {
        s.send(edit(address, 4) + edit(address, 4, remote: true))
    }
    #expect(try s.snapshot() == initial)
    // A and B have separate filters. Editing B from A affects only B.
    s.send(edit(0x32, 7, remote: true))
    let onB = try s.snapshot()
    #expect(onB != initial)
    s.send(impulse(91))
    let a = s.render(frames: 4096)
    try s.restore(initial)
    s.send(impulse(91))
    #expect(s.render(frames: 4096) == a)
    try s.restore(onB)
    s.send(impulse(91), port: .b)
    #expect(s.render(frames: 4096) != a)
    s.send(Wire.gsReset, port: .b)
    #expect(try s.snapshot().count == initial.count)
}

@Test func gsReturnFilteredCascadesMatchAcrossBlocksAndDoNotLeakHistory() throws {
    let s = try gsBurst()
    let chunks = [1, 63, 64, 17, 19, 71, 512, 127, 10_003, 6, 9_000, 48_999]
    let total = chunks.reduce(0, +)
    for character: UInt8 in [0, 3, 4, 5, 6, 7] {
        s.reset()
        for (field, value): (UInt8, UInt8) in [
            (0x31, character), (0x32, 3), (0x34, 5), (0x35, 112), (0x37, 73), (0x39, 2),
            (0x3f, 127), (0x40, 100), (0x51, 7), (0x52, 59), (0x5a, 63)
        ] { s.send(edit(field, value)) }
        let saved = try s.snapshot()
        s.send(impulse(93))
        let reference = s.render(frames: total)
        #expect(peak(Array(reference.dropFirst(7000))) > 0)
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        s.send(impulse(93))
        #expect(chunks.flatMap { s.render(frames: $0) } == reference)
        s.reset()
        #expect(peak(s.render(frames: total)) == 0)
    }
}

@Test func gsReturnSC55CanRouteReverbIntoChorusWithoutFeedingTheDryVoice() throws {
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try gsBurst(profile)
        func play(_ amount: UInt8) throws -> [Float] {
            s.reset()
            s.send(edit(0x36, amount))
            let state = try s.snapshot()
            s.reset()
            try s.restore(state)
            s.send(impulse(91))
            return s.render(frames: 14_000)
        }
        let wet = try play(127), reference = try play(0)
        #expect(wet.prefix(3200) == reference.prefix(3200))
        #expect((wet != reference) == (profile == .sc55))
    }
}

@Test func gsReturnBidirectionalSendsDecayAtMaximumFeedback() throws {
    let s = try gsBurst(.sc55, rate: 8_000)
    for family: UInt8 in [0, 4, 5, 6, 7] {
        s.reset()
        s.send(edit(0x31, family))
        for field: UInt8 in [0x33, 0x34, 0x35, 0x36, 0x3a, 0x3b, 0x3f] { s.send(edit(field, 127)) }
        s.send(impulse(91))
        let a = s.render(frames: 88_000)
        #expect(a.allSatisfy { $0.isFinite && abs($0) < 2 })
        #expect(peak(Array(a[2000..<16_000])) > 0.001)
        let b = s.render(frames: 400_000)
        #expect(b.allSatisfy { $0.isFinite && abs($0) < 2 })
        #expect(peak(Array(b.suffix(4096))) == 0)
    }
}

@Test func gsReturnDefaultProgramsMatchTheModuleParameters() throws {
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try gsBurst(profile)
        let baseline = try s.snapshot()
        for (a, v): (UInt8, UInt8) in [
            (0x31, 4), (0x32, 0), (0x33, 64), (0x34, 64), (0x35, 0), (0x37, 0),
            (0x39, 0), (0x3a, 64), (0x3b, 8), (0x3c, 80), (0x3d, 3), (0x3e, 19), (0x3f, 0),
            (0x40, 0), (0x51, 0), (0x52, 97), (0x53, 1), (0x54, 1), (0x55, 127),
            (0x56, 0), (0x57, 0), (0x58, 64), (0x59, 80), (0x5a, 0)
        ] { s.send(edit(a, v)) }
        #expect(try s.snapshot() == baseline)
        s.send(edit(0x30, 4) + edit(0x38, 2) + edit(0x50, 0))
        #expect(try s.snapshot() == baseline)
    }
}
