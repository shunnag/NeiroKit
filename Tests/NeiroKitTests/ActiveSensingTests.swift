// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private let note: [UInt8] = [0x90, 69, 127]
private let dry: [UInt8] = [0xb0, 91, 0, 93, 0]

@Test func sensingDependsOnAnActualFEAndTheCurrentProfile() throws {
    let bank = try Fixture.bank()
    for mode in [MIDIProfile.automatic, .gm, .xg, .xgLite, .xgLiteExtended, .sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: .init(profile: mode))
        let limit = [MIDIProfile.sc55, .sc55Map, .sc88, .sc88Pro].contains(mode) ? 20_160 : 14_400
        s.send(dry + note + [0xf8, 0xfa, 0xfc])
        #expect(peak(s.render(frames: 25_000)) > 0)
        #expect(s.activeVoices == 1)
        s.send(0xfe)
        let result = s.render(frames: limit + 160)
        #expect(peak(Array(result[(limit - 160) * 2 ..< limit * 2])) > 0.01)
        #expect(result.suffix(320).allSatisfy { $0 == 0 })
        #expect(s.activeVoices == 0)
        // The link is now unmonitored until another FE.
        s.send(note)
        _ = s.render(frames: limit + 1)
        #expect(s.activeVoices == 1)
    }
}

@Test func sensingUsesTheProfileSelectedBySystemExclusive() throws {
    let s = try Fixture.synth()
    s.send([0xfe] + Wire.gsReset + dry + note)
    s.advance(frames: 18_480)
    #expect(s.activeVoices == 1)
    s.advance(frames: 1)
    #expect(s.activeVoices == 0)
    s.send([0xfe] + Wire.xgOn + dry + note)
    s.advance(frames: 13_200)
    #expect(s.activeVoices == 1)
    s.advance(frames: 1)
    #expect(s.activeVoices == 0)
}

@Test func sensingAcceptsDataAtTheBoundaryAndClearsInterruptedMessages() throws {
    let s = try Fixture.synth()
    s.send([0x90, 69, 0xfe, 127])
    for b: UInt8 in [0xf8, 0xfa, 0xfb, 0xfc, 0xfe, 0x90, 70] {
        _ = s.render(frames: 13_200)
        #expect(s.activeVoices == 1)
        s.send(b)
    }
    _ = s.render(frames: 13_201)
    s.send([127, 72, 127])
    #expect(s.activeVoices == 0)
    // A truncated GM System On cannot complete after a timeout in silence.
    s.send([0xf0, 0x7e, 0xfe, 0x7f])
    s.advance(frames: 13_201)
    s.send([9, 1, 0xf7])
    #expect(s.selection()?.map == .automatic)
}

@Test func sensingFollowsReassignedPartsAndKeepsTheOtherPortAudible() throws {
    let s = try Synthesizer(soundFont: Fixture.bank(), sampleRate: 44_000, configuration: .init(profile: .xg))
    // Parts A1 and B2 both listen on B1. Part B1 listens on A1.
    s.send(Wire.xg([8, 0, 4, 16]) + Wire.xg([8, 17, 4, 16]) + Wire.xg([8, 16, 4, 0]))
    s.send([0xfe] + dry + note, port: .a)
    s.send(dry + [0x90, 81, 127], port: .b)
    #expect(s.activeVoices == 3)
    _ = s.render(frames: 12_000)
    s.send(0xfe, port: .b)
    _ = s.render(frames: 1_201)
    #expect(s.activeVoices == 2)
    #expect(abs(frequency(s.render(frames: 4_096)) - 880) < 2)
    _ = s.render(frames: 8_000)
    #expect(s.activeVoices == 0)
}

@Test func sensingResetsPedalsBendAndExpressionButKeepsTheProgram() throws {
    let s = try Fixture.synth(), ref = try Fixture.synth()
    let setup: [UInt8] = [0xc0, 1, 0xb0, 7, 83, 10, 88]
    s.send(setup + [0xfe, 0xb0, 11, 0, 64, 127, 0xe0, 0, 1] + note + [0x80, 69, 0])
    ref.send(setup)
    _ = s.render(frames: 13_201)
    #expect(s.activeVoices == 0)
    s.send(note)
    ref.send(note)
    #expect(s.render(frames: 1_024) == ref.render(frames: 1_024))
    s.send([0x80, 69, 0])
    _ = s.render(frames: 2_048)
    #expect(s.activeVoices == 0)
}

@Test func sensingIsTransientAcrossResetAndSnapshotRestore() throws {
    let s = try Fixture.synth()
    s.send(0xf7)
    let plain = try s.snapshot()
    s.send(0xfe)
    #expect(try s.snapshot() == plain)
    try s.restore(plain)
    s.send(note)
    s.advance(frames: 14_000)
    #expect(s.activeVoices == 1)
    s.send(0xfe)
    s.reset()
    s.send(note)
    s.advance(frames: 14_000)
    #expect(s.activeVoices == 1)
}

@Test func sensingPreservesIntegerAndPlanarMixDestinationsAcrossTheDeadline() throws {
    let s = try Fixture.synth(), ref = try Fixture.synth()
    s.send([0xfe] + note)
    ref.send(note)
    var dst = [Int32](repeating: 314, count: 26_800)
    var first = [Int32](repeating: 314, count: 26_400)
    dst.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    first.withUnsafeMutableBufferPointer { ref.mix(into: $0) }
    #expect(dst.prefix(26_400).elementsEqual(first))
    #expect(dst.suffix(400).allSatisfy { $0 == 314 })
    // A silent bus must advance the armed timer as well.
    s.send(0xfe)
    dst.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    s.send(note)
    s.advance(frames: 15_000)
    #expect(s.activeVoices == 1)
    s.send(0xfe)
    var left = [Float](repeating: 0.25, count: 13_400)
    var right = [Float](repeating: 0.5, count: 13_400)
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in s.mix(left: l, right: r) }
    }
    #expect(left.prefix(13_200).contains { $0 != 0.25 })
    #expect(left.suffix(200).allSatisfy { $0 == 0.25 })
    #expect(right.suffix(200).allSatisfy { $0 == 0.5 })
}
