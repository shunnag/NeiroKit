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

@Test func crossDelayInputSelectionUsesBothParameterBytes() throws {
    // XG Specifications 1.26 pp. 21, 28, 30. Parameter 4 defaults to
    // the right input. Valid values are L (0), R (1), and L+R (2).
    let s = try burstSynth()
    func render(_ bytes: [UInt8]) -> [Float] {
        s.send(variation(8, [1: 100, 2: 200, 3: 64]) + bytes + hit)
        return s.render(frames: 1_100)
    }
    func input(_ msb: UInt8, _ lsb: UInt8) -> [UInt8] {
        Wire.xg([2, 1, 0x48, msb, lsb])
    }
    let left = render(input(0, 0))
    let right = render(input(0, 1))
    let both = render(input(0, 2))
    #expect(render([]).elementsEqual(right))
    for invalid in [input(0, 3), input(2, 0)] {
        #expect(render(invalid).elementsEqual(right))
        #expect(render(input(0, 2) + invalid).elementsEqual(both))
    }
    // The left input crosses to the right after 10 ms and the right
    // input crosses to the left after 20 ms. Ignore the dry attack.
    for (signal, first, second) in [(left, true, false), (right, false, true), (both, true, true)] {
        let early = Array(signal[880..<1_080])
        let late = Array(signal[1_760..<1_960])
        #expect(peak(early) == 0 && peak(late, channel: 1) == 0)
        #expect((peak(early, channel: 1) > 0.01) == first)
        #expect((peak(late) > 0.01) == second)
    }
}

private let systemBus = Wire.xg([2, 1, 0x5a, 1])
private let insertBus = Wire.xg([2, 1, 0x5a, 0])
private let sendMax: [UInt8] = [0xb0, 94, 127]
private let sendZero: [UInt8] = [0xb0, 94, 0]
private let dryHit: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 127]

// A short non-looping source, followed by a stereo repeat at 10 ms.
// Change the connection before playing so this checks the stored level.
private func afterSwitch(_ commands: [UInt8], port: MIDIPort = .a, restore: Bool = false) throws -> [Float] {
    let s = try burstSynth()
    s.send(variation(6, [1: 100, 2: 100], part: 127))
    s.send(commands, port: port)
    if restore {
        let image = try s.snapshot()
        s.reset()
        try s.restore(image)
    }
    s.send(systemBus)
    s.send(dryHit, port: port)
    #expect(peak(s.render(frames: 128)) > 0.01)
    return s.render(frames: 512)
}

@Test func xgReceptionDoesNotDeferCC94UntilTheSystemBusIsConnected() throws {
    for port: MIDIPort in [.a, .b] {
        for restore in [false, true] {
            let early = try afterSwitch(sendMax, port: port, restore: restore)
            let accepted = try afterSwitch(systemBus + sendMax, port: port, restore: restore)
            #expect(peak(early) == 0)
            #expect(peak(accepted) > 0.01)
            let edits = systemBus + sendMax + insertBus + sendZero
            let retained = try afterSwitch(edits, port: port, restore: restore)
            #expect(retained == accepted)
        }
    }
}

@Test func xgReceptionUsesTheConnectionEvenWithNoActiveProgramAndAllowsDirectEdits() throws {
    let reference = try afterSwitch(systemBus + sendMax)
    let direct = Wire.xg([8, 0, 0x14, 127])
    #expect(try afterSwitch(direct + sendZero, restore: true) == reference)
    // System can receive CC94 while the return is silent. A new type
    // restores its time parameters, so set both taps to 10 ms again.
    let clear = Wire.xg([2, 1, 0x40, 0, 0])
    let stereo = Wire.xg([2, 1, 0x40, 6, 0])
    let taps = Wire.xg([2, 1, 0x42, 0, 100]) + Wire.xg([2, 1, 0x44, 0, 100])
    let edited = systemBus + clear + sendMax + stereo + taps
    #expect(try afterSwitch(edited) == reference)
}

@Test func xgReceptionObservesLiveOrderAcrossConnectionChangesAtOneTimestamp() throws {
    let zone = Fixture.Zone(generators: [(33, -32768), (34, -32768), (53, 0)])
    let sf = try Fixture.bank(Fixture.sf2(zones: [zone])).preparing([.init(bank: 0, program: 0)])
    func play(early: Bool, enabled: Bool, late: Bool) throws -> [Float] {
        let live = try LiveInstrument(prepared: sf, sampleRate: 44_000)
        #expect(live.sendSystemExclusive(Wire.xgOn))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x40, 6, 0])))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x42, 0, 100])))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x44, 0, 100])))
        if early { #expect(live.send(0xb0, 94, 127)) }
        #expect(live.sendSystemExclusive(systemBus))
        if enabled { #expect(live.send(0xb0, 94, 127)) }
        #expect(live.sendSystemExclusive(insertBus))
        if late { #expect(live.send(0xb0, 94, 0)) }
        #expect(live.sendSystemExclusive(systemBus))
        #expect(live.send(0xb0, 91, 0))
        #expect(live.send(0x90, 69, 127))
        var y = [Float](repeating: .nan, count: 2 * 640)
        y.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(peak(Array(y.prefix(256))) > 0.01)
        return Array(y.dropFirst(256))
    }
    let dry = try play(early: true, enabled: false, late: false)
    let wet = try play(early: false, enabled: true, late: false)
    #expect(peak(dry) == 0)
    #expect(peak(wet) > 0.01)
    let retained = try play(early: false, enabled: true, late: true)
    #expect(retained == wet)
}
