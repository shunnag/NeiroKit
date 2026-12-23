// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

// Send each message immediately to the reference. CC80 is unused in
// these patches and forces the complete zone update before a sample.
// The live side must agree even when the queue merges adjacent edits.
private struct PedalPair {
    let live: LiveInstrument
    let reference: Synthesizer

    init(_ profile: MIDIProfile = .xg, bank: SoundFont? = nil) throws {
        let source = try bank ?? Fixture.bank()
        let ready = try source.preparing([.init(bank: 0, program: 0)])
        let settings = MIDIConfiguration(profile: profile)
        live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: settings)
        reference = try Synthesizer(soundFont: source, configuration: settings)
    }

    func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
        #expect(live.send(status, a, b))
        #expect(reference.sendChannelMessage(status, a, b))
    }

    func parameter(_ bytes: [UInt8]) {
        #expect(live.sendSystemExclusive(bytes))
        reference.send(bytes)
    }

    @discardableResult
    func check(_ frames: Int) -> [Float] {
        #expect(reference.sendChannelMessage(0xb0, 80, 0))
        let expected = reference.render(frames: frames)
        var actual = [Float](repeating: .nan, count: 2 * frames)
        actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(actual.elementsEqual(expected) { $0.bitPattern == $1.bitPattern })
        #expect(live.overruns == 0)
        return actual
    }
}

@Test func pedalUpdatesKeepAssignedPitchAndOrdinaryNotesIndependent() throws {
    for profile: MIDIProfile in [.xg, .sc88Pro] {
        let p = try PedalPair(profile)
        // Both receivers expect individual parameter changes here.
        // Verify the pitch on a held A4 before comparing the two gates.
        if profile == .xg {
            p.parameter(Wire.xg([8, 0, 0x59, 64]))
            p.parameter(Wire.xg([8, 0, 0x5a, 76]))
            p.parameter(Wire.xg([8, 0, 0x60, 66]))
            p.parameter(Wire.xg([8, 0, 0x61, 52]))
        } else {
            p.parameter(Wire.gs([0x40, 0x11, 0x1f, 64]))
            p.parameter(Wire.gs([0x40, 0x11, 0x20, 66]))
            p.parameter(Wire.gs([0x40, 0x21, 0x40, 76]))
            p.parameter(Wire.gs([0x40, 0x21, 0x50, 52]))
        }
        p.send(0xb0, 91, 0)
        p.send(0x90, 69, 110)
        func pitch() -> Double { frequency(p.check(4_096), rate: 48_000) }
        #expect(abs(pitch() - 440) < 1)
        p.send(0xb0, 66, 127)
        #expect(abs(pitch() - 220) < 1)
        p.send(0xb0, 64, 127)
        #expect(abs(pitch() - 440) < 1)
        p.send(0xb0, 64, 0)
        #expect(abs(pitch() - 220) < 1)
        p.send(0x90, 70, 105)
        p.send(0xb0, 64, 127)
        p.send(0x80, 69, 0)
        p.send(0x80, 70, 0)
        p.check(1_011)
        p.send(0xb0, 64, 0)
        let captured = p.check(1_027)
        #expect(captured.suffix(128).contains { $0 != 0 })
        // Only the note present when sostenuto was pressed is held.
        #expect(abs(pitch() - 220) < 1)
        p.send(0xb0, 66, 0)
        #expect(p.check(1_033).suffix(128).allSatisfy { $0 == 0 })
    }
}

@Test func pedalUpdatesRespectBothCustomModulatorSourcesAndLatchedValues() throws {
    for number: UInt8 in [64, 66, 67, 71, 74] {
        for route in [[128 | Int(number), 48, 500, 0, 0],
                      [2, 52, -80, 128 | Int(number), 0],
                      [0x80, 17, 480, 0, 0]] {
            let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: [route])
            let source = try Fixture.bank(Fixture.sf2(zones: [zone]))
            let imported = try Fixture.bank().importing([.init(bank: 0, program: 0)], from: source)
            let p = try PedalPair(.gm, bank: imported)
            p.send(0x90, 69, 99)
            p.check(128)
            // Bank Select is stored without a note refresh. A subsequent
            // pedal or tone change must pick up that custom input.
            p.send(0xb0, 0, 117)
            p.send(0xb0, number, 113)
            p.check(257)
            p.send(0xb0, number, 13)
            p.check(113)
        }
    }
}

@Test func pedalUpdatesRetainModulationWithIndependentWheelDepth() throws {
    let p = try PedalPair()
    p.parameter(Wire.xg([8, 0, 0x22, 53]))
    p.send(0xb0, 1, 112)
    for key: UInt8 in 56...68 { p.send(0x90, key, 100) }
    p.check(5_123)
    for i: UInt8 in 0..<16 {
        p.send(0xb0, i & 1 == 0 ? 64 : 66, i & 2 == 0 ? 127 : 0)
        p.check(17 + Int(i))
    }
    p.send(0xb0, 123, 0)
    p.send(0xb0, 121, 0)
    p.check(1_012)
}

@Test func pedalUpdatesKeepFilterBypassAndPitchEditsInOrder() throws {
    let p = try PedalPair()
    for velocity: UInt8 in [35, 63, 64, 118] {
        p.send(0x90, 62 + velocity / 11, velocity)
    }
    p.send(0xb0, 74, 26)
    p.check(771)
    for i: UInt8 in 0..<16 {
        // Deliberately enter and leave bypass without rendering in between.
        p.send(0xb0, 71, 0)
        p.send(0xb0, 74, 127)
        p.send(0xb0, 74, 41)
        p.send(0xb0, 71, i + 69)
        p.send(0xb0, 67, i & 1 == 0 ? 63 : 64)
        p.send(0xb0, 11, 125 - i)
        if i & 2 != 0 { p.send(0xe0, i, 88 - i) }
        if i & 4 != 0 { p.send(0xb0, 1, i * 7) }
        if i & 8 != 0 { p.send(0xb0, 64, 127) }
        p.check(17 + Int(i))
    }
    p.send(0xb0, 123, 0)
    p.send(0xb0, 64, 0)
    p.check(1_013)
}
