// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let noDry = Wire.xg([8, 0, 0x11, 0])
private let note: [UInt8] = [0x90, 69, 127]
private let roomOnly: [UInt8] = noDry + [0xb0, 91, 127, 93, 0] + note
private let chorusOnly: [UInt8] = noDry + [0xb0, 91, 0, 93, 127] + note
private let direct: [UInt8] = [0xb0, 91, 0, 93, 0] + note

private func burst(_ rate: Int = 44000, cycles: Int = 1) throws -> Synthesizer {
    let data = Fixture.sf2(cycles: cycles, zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    return try Synthesizer(soundFont: Fixture.bank(data), sampleRate: rate, polyphony: 4)
}

private func fx(_ address: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.xg([2, 1, address, value])
}

private func type(_ address: UInt8, _ high: UInt8, _ low: UInt8 = 0) -> [UInt8] {
    Wire.xg([2, 1, address, high, low])
}

private func firstFrame(_ signal: [Float]) -> Int {
    (signal.firstIndex(where: { $0 != 0 }) ?? signal.count) / 2
}

private func power(_ signal: [Float]) -> Double {
    signal.reduce(0.0) { $0 + Double($1) * Double($1) }
}

@Test func xgHallReflectionsHonorInitialDelayAndDoNotMoveTheDrySignal() throws {
    for rate in [32_000, 44_000, 48_000, 96_000] {
        let s = try burst(rate)
        func run(_ config: [UInt8], _ msg: [UInt8]) -> [Float] {
            s.send(Wire.xgOn + config + msg)
            return s.render(frames: rate / 8)
        }
        let dry = run([], direct)
        let delay = Int((0.0127 * Double(rate)).rounded())
        let hall = run([], roomOnly)
        #expect(peak(hall) > 0.001)
        #expect(firstFrame(hall) == delay + firstFrame(dry))
        let both = run([], [0xb0, 91, 127] + note)
        #expect(both.prefix(delay * 2).elementsEqual(dry.prefix(delay * 2)))
        #expect(both.dropFirst(delay * 2).elementsEqual(hall.dropFirst(delay * 2)))
        let last = run(fx(4, 63), roomOnly)
        #expect(firstFrame(last) == Int((0.0993 * Double(rate)).rounded()) + firstFrame(dry))
        #expect(run(fx(4, 64), roomOnly).elementsEqual(hall))
    }
}

@Test func xgSpaceReturnsArePannedAfterTheChorusSendToRoom() throws {
    let s = try burst()
    // One 100-sample note with the dry path closed. Zero modulation and
    // no feedback give exactly one delayed burst at the chorus output.
    let chorus = fx(0x23, 0) + fx(0x24, 64) + fx(0x25, 100) + fx(0x2d, 1)
    let send = fx(0x2e, 127) + fx(0x0d, 127)
    func play(_ edits: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + chorus + edits + chorusOnly)
        return s.render(frames: 8192)
    }
    let single = play([])
    #expect(firstFrame(single) >= 440 && firstFrame(single) < 445)
    #expect(peak(single) > 0 && peak(single, channel: 1) == 0)
    #expect(single.dropFirst(1200).allSatisfy { $0 == 0 })
    let joined = play(send)
    #expect(peak(joined) == peak(single))
    #expect(peak(joined, channel: 1) > 0.001)
    #expect(joined.prefix(1900).elementsEqual(single.prefix(1900)))
    #expect(play(send + type(0, 0)).elementsEqual(single))
    #expect(play(send + type(0x20, 0)).allSatisfy { $0 == 0 })
    #expect(play(send + fx(0x0c, 0)).elementsEqual(single))
    #expect(play(send + fx(0x2c, 0)).allSatisfy { $0 == 0 })
}

@Test func xgEarlyAndLateFieldsHaveIndependentOnsetsDampingAndDecay() throws {
    let s = try burst(cycles: 8)
    func play(_ edits: [UInt8]) -> [Float] {
        // Bypass both input filters and use 12.7ms initial delay.
        s.send(Wire.xgOn + fx(5, 0) + fx(6, 60) + edits + roomOnly)
        return s.render(frames: 24_000)
    }
    let early = play(fx(0x12, 1))
    #expect(firstFrame(early) >= 559 && firstFrame(early) < 563)
    #expect(early.dropFirst(6000).allSatisfy { $0 == 0 })
    let late = fx(0x12, 127) + fx(0x10, 32)
    let bright = play(late + fx(0x13, 10))
    #expect(firstFrame(bright) > 559 + 2222)
    #expect(peak(bright) > 0.001 && peak(bright, channel: 1) > 0.001)
    #expect(power(play(late + fx(0x13, 2))) < 0.3 * power(bright))
    let short = play(late + fx(0x13, 10) + fx(2, 0))
    #expect(power(Array(short.suffix(8000))) < 0.01 * power(Array(bright.suffix(8000))))
    s.send(Wire.xgOn)
    #expect(s.render(frames: 4096).allSatisfy { $0 == 0 })
}

@Test func xgSystemPresetAvailabilityAndFallbackAreSpecificToTheBlock() throws {
    let s = try burst()
    func play(_ request: [UInt8], _ note: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + request + note)
        return s.render(frames: 6144)
    }
    for (address, rows, input) in [(UInt8(0), [1, 2, 3, 4, 16, 17, 18, 19], roomOnly),
                                  (UInt8(32), [65, 66, 67, 68, 72, 87], chorusOnly)] {
        for row in rows {
            let base = play(type(address, UInt8(row)), input)
            #expect(peak(base) > 0.0001, "No output for row \(row)")
            #expect(base.allSatisfy { $0.isFinite })
            #expect(play(type(address, UInt8(row), 127), input).elementsEqual(base))
        }
    }
    #expect(play(type(0, 65), roomOnly).allSatisfy { $0 == 0 })
    #expect(play(type(32, 2), chorusOnly).allSatisfy { $0 == 0 })
    #expect(!play(type(0, 1, 1), roomOnly).elementsEqual(play(type(0, 1), roomOnly)))
    #expect(!play(type(32, 65, 8), chorusOnly).elementsEqual(play(type(32, 65), chorusOnly)))
}

@Test func xgSystemTailAndChorusPhaseAreIndependentOfRenderBoundaries() throws {
    let a = try burst(), b = try burst()
    a.send(Wire.xgOn + type(0, 0x12) + type(32, 66, 8))
    a.send(fx(0x2e, 67) + fx(0x10, 63) + fx(0x14, 82))
    let saved = try a.snapshot()
    try b.restore(saved)
    #expect(try b.snapshot() == saved)
    // Advance first with no voices and then with an active dry voice.
    _ = a.render(frames: 543)
    _ = b.render(frames: 541)
    _ = b.render(frames: 2)
    for s in [a, b] {
        s.send(direct)
        _ = s.render(frames: 100)
        s.send(chorusOnly)
    }
    let blocks = [1, 63, 7, 11, 99, 1023, 511, 9922, 31, 19_000]
    let reference = a.render(frames: blocks.reduce(0, +))
    #expect(peak(reference) > 0.0001)
    #expect(power(Array(reference.suffix(8192))) > 0)
    #expect(blocks.flatMap { b.render(frames: $0) }.elementsEqual(reference))
}

private func assignment(_ slot: UInt8, _ kind: UInt8, _ alt: UInt8 = 0) -> [UInt8] {
    if slot == 2 { return type(64, kind, alt) + fx(0x5b, 0) }
    return Wire.xg([3, slot, 0, kind, alt]) + Wire.xg([3, slot, 12, 0])
}

private func parameter(_ slot: UInt8, _ number: UInt8, _ value: UInt8) -> [UInt8] {
    if slot == 2 { return type(0x40 + 2 * number, 0, value) }
    return Wire.xg([3, slot, number + 1, value])
}

@Test func xgKaraokeDelayChangesSlotsWithoutReadingPreviousHistory() throws {
    let s = try burst()
    // Table 7: code 127 = 400.0 ms. All three slots accept this program.
    for slot: UInt8 in 0...2 {
        let filtered = assignment(slot, 20, 2) + parameter(slot, 1, 127) + parameter(slot, 2, 64)
        // The Karaoke 3 HPF and LPF ring after the burst. Retain their
        // response in this run, then bypass both to isolate the ring.
        s.send(Wire.xgOn + filtered + parameter(slot, 10, 127) + direct)
        _ = s.render(frames: 17_720)
        #expect(peak(s.render(frames: 320)) > 0.001)
        #expect(peak(s.render(frames: 18_000)) < 0.003)
        let config = filtered + parameter(slot, 3, 0) + parameter(slot, 4, 60)
        s.send(Wire.xgOn + config + parameter(slot, 10, 127) + direct)
        #expect(peak(s.render(frames: 17_600)) == 0)
        #expect(peak(s.render(frames: 120)) > 0.01)
        #expect(peak(s.render(frames: 18_000)) == 0)
        s.send(config + parameter(slot, 10, 1) + direct)
        #expect(peak(s.render(frames: 120)) > 0.01)
        #expect(peak(s.render(frames: 18_000)) == 0)
        s.send(config + parameter(slot, 10, 127) + direct)
        _ = s.render(frames: 12_345)
        s.send(assignment(slot, 2, 1) + parameter(slot, 10, 127))
        #expect(s.render(frames: 20_000).allSatisfy { $0 == 0 })
    }
}

@Test func xgGatedReflectionsStayOnVariationAndReverseTheirEnvelope() throws {
    let s = try burst()
    func play(_ slot: UInt8, _ kind: UInt8) -> [Float] {
        var edits = parameter(slot, 2, 25) + parameter(slot, 3, 0) + parameter(slot, 4, 16)
        edits += parameter(slot, 6, 0) + parameter(slot, 7, 60) + parameter(slot, 10, 127)
        s.send(Wire.xgOn + assignment(slot, kind) + edits + direct)
        return s.render(frames: 11_000)
    }
    for kind: UInt8 in [9, 10, 11] {
        for slot: UInt8 in [0, 1] { #expect(firstFrame(play(slot, kind)) < 3) }
        let wet = play(2, kind)
        #expect(firstFrame(wet) >= 1113 && firstFrame(wet) < 1117)
        #expect(peak(wet) > 0.01)
        #expect(wet.suffix(2000).allSatisfy { $0 == 0 })
    }
    let fwd = play(2, 10), rev = play(2, 11)
    #expect(power(Array(fwd.prefix(6000))) > 2 * power(Array(rev.prefix(6000))))
    #expect(power(Array(rev.suffix(9000))) > 2 * power(Array(fwd.suffix(9000))))
}

@Test func xgDecayAndMixEditsWhileRingingDoNotClearAnyOfTheFiveTails() throws {
    let s = try burst()
    for slot: UInt8 in 0...2 {
        s.send(Wire.xgOn + assignment(slot, 1) + parameter(slot, 10, 127) + direct)
        _ = s.render(frames: 500)
        s.send(parameter(slot, 1, 48))
        #expect(peak(s.render(frames: 800)) > 0.001)
        s.send(parameter(slot, 10, 80))
        #expect(peak(s.render(frames: 4000)) > 0.001)
    }
    s.send(Wire.xgOn + roomOnly)
    _ = s.render(frames: 500)
    s.send(fx(2, 53))
    #expect(peak(s.render(frames: 800)) > 0.001)
    s.send(Wire.xgOn + chorusOnly)
    _ = s.render(frames: 250)
    s.send(fx(0x22, 20))
    #expect(peak(s.render(frames: 1600)) > 0.001)
}

@Test func xgRoomDensityRangeIsSpecificToTheBlock() throws {
    let s = try burst()
    for slot: UInt8 in 0...2 {
        s.send(Wire.xgOn + assignment(slot, 1))
        let address: [UInt8] = slot == 2 ? [2, 1, 0x71] : [3, slot, 0x21]
        s.send(Wire.xg(address + [2]))
        let state = try s.snapshot()
        s.send(Wire.xg(address + [4]))
        #expect(try (s.snapshot() == state) == (slot != 2))
    }
}

@Test func xgPartPanDoesNotPanTheSharedHallReturn() throws {
    let s = try burst()
    let right = Wire.xg([8, 0, 0x0e, 127])
    s.send(Wire.xgOn + right + note)
    let initial = s.render(frames: 559)
    #expect(peak(initial) < 0.0001)
    #expect(peak(initial, channel: 1) > 0.1)
    let reflected = s.render(frames: 2000)
    #expect(peak(reflected) > 0.0001 && peak(reflected, channel: 1) > 0.0001)
}

@Test func xgNeutralInsertPreservesSoundFontSendsAndTheirDelay() throws {
    for generator in [15, 16] {
        let zone = Fixture.Zone(generators: [(generator, 400), (33, -32768), (34, -32768), (53, 0)])
        let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
        func play(_ program: [UInt8]) -> [Float] {
            s.send(Wire.xgOn + program + noDry + direct)
            return s.render(frames: 5000)
        }
        let reference = play([])
        #expect(peak(reference) > 0.001)
        // A unity effect must not replace the SoundFont send with CC91
        // or CC93. Both controllers are zero in this test.
        for slot: UInt8 in 0...2 {
            let neutral = assignment(slot, 1) + parameter(slot, 10, 1)
            let wet = play(neutral)
            #expect(firstFrame(wet) == firstFrame(reference))
            let difference = zip(wet, reference).map { abs($0 - $1) }.max() ?? 1
            #expect(difference < 0.00001)
        }
    }
}

@Test func xgPostInsertionDrumSendsRespectIndividualKeys() throws {
    let s = try burst()
    let setup = Wire.xgOn + Wire.xg([3, 0, 0, 1, 0]) + Wire.xg([3, 0, 12, 9])
        + Wire.xg([3, 0, 11, 1]) + Wire.xg([8, 9, 0x11, 0])
    for (control, id) in [(UInt8(91), UInt8(5)), (93, 6)] {
        let send: [UInt8] = [0xb9, 91, 0, 93, 0, control, 127]
        for key: UInt8 in [69, 70] {
            s.send(setup + Wire.xg([0x30, 69, id, 0]) + send + [0x99, key, 127])
            let signal = s.render(frames: 5000)
            #expect((peak(signal) > 0.001) == (key == 70))
        }
    }
}

@Test func xgUnequalLayerSendsDoNotDependOnRenderSize() throws {
    let sound = Fixture.sf2(zones: [
        .init(generators: [(16, 700), (33, -32768), (34, -32768), (53, 0)]),
        .init(generators: [(16, 100)] + Fixture.base + [(53, 1)])
    ])
    let a = try Fixture.synth(sound), b = try Fixture.synth(sound)
    for s in [a, b] {
        s.send(Wire.xgOn + assignment(1, 0x49) + noDry + direct)
    }
    // Layer one ends at frame 100, inside the second 64-frame chunk.
    let blocks = [1, 63, 3, 25, 1, 7, 1, 14, 88, 97, 18, 6819]
    let output = a.render(frames: blocks.reduce(0, +))
    #expect(peak(output) > 0.0001)
    #expect(blocks.flatMap { b.render(frames: $0) }.elementsEqual(output))
}
