// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

@Test func runningStatusRealTimeInterleavingAndFragmentation() throws {
    let a = try Fixture.synth(), b = try Fixture.synth()
    a.send([0xc0, 1, 0xc0, 0, 0x90, 69, 100, 0x90, 72, 90, 0x90, 76, 80])
    for byte: UInt8 in [0xc0, 1, 0xfe, 0, 0x90, 69, 0xf8, 100, 72, 0xfa, 90, 76, 80] {
        b.send(byte)
    }
    #expect(b.activeVoices == 3)
    let fragmented = [1, 7, 255, 1024, 2810].flatMap { b.render(frames: $0) }
    #expect(a.render(frames: fragmented.count / 2) == fragmented)
    b.send([69, 0, 72, 0, 76, 0])
    _ = b.render(frames: 2000)
    #expect(b.activeVoices == 0)
    b.send([0x90, 69, 0xf2, 0, 100, 69, 127]) // System common cancels running status.
    #expect(b.activeVoices == 0)
}

@Test func pedalsNotePairsAndReset() throws {
    let s = try Fixture.synth()
    s.send([0x90, 69, 100, 69, 120, 0xb0, 64, 127])
    _ = s.render(frames: 100)
    s.send([0x80, 69, 0])
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 2)
    s.send([0xb0, 64, 0])
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 66, 127, 0x90, 72, 127])
    _ = s.render(frames: 100)
    s.send([0xb0, 123, 0])
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 121, 0])
    _ = s.render(frames: 3000)
    #expect(s.activeVoices == 0)
    s.send([0x90, 65, 127, 0x91, 66, 127, 0xb0, 120, 0])
    #expect(s.activeVoices == 1)
    s.send(0xff)
    #expect(s.activeVoices == 0)
    #expect(peak(s.render(frames: 256)) == 0)
}

@Test func tuningAndContinuousControls() throws {
    let s = try Fixture.synth()
    s.send([0x90, 69, 127])
    let base = s.render(frames: 4400)
    s.send([0xb0, 101, 0, 100, 0, 6, 12, 0xe0, 127, 127])
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
    s.send([0xe0, 0, 64, 0xb0, 101, 0, 100, 2, 6, 52])
    #expect(abs(frequency(s.render(frames: 4400)) - 220) < 1)
    s.send([0xb0, 6, 64, 10, 0])
    let left = s.render(frames: 500)
    #expect(peak(left) > peak(base))
    #expect(peak(left, channel: 1) < 0.0001)
    s.send([0xb0, 10, 127, 7, 64])
    let right = s.render(frames: 500)
    #expect(peak(right) < 0.0001)
    #expect(peak(right, channel: 1) < peak(base) && peak(right, channel: 1) > 0.01)
    s.send([0xb0, 11, 0])
    #expect(peak(s.render(frames: 500), channel: 1) < 0.0001)
}

@Test func banksProgramAndChannelTen() throws {
    let s = try Fixture.synth()
    s.send([0xc0, 1, 0x90, 69, 127])
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
    s.send([0xb0, 120, 0, 0xc9, 1, 0x99, 69, 127]) // Fall back to kit 0.
    #expect(abs(frequency(s.render(frames: 4400)) - 440) < 1)
    let variant = Fixture.Patch(name: "Variation", bank: 8, program: 0, zones: Fixture.high.zones)
    let gs = try Fixture.synth(Fixture.sf2(patches: [Fixture.piano, variant]))
    gs.send([0xb0, 0, 8, 0xc0, 0, 0x90, 69, 127])
    #expect(abs(frequency(gs.render(frames: 4400)) - 880) < 1)
    gs.send([0xf0, 0x43, 0x10, 0x4c, 0, 0, 0x7e, 0, 0xf7, 0xb0, 32, 8, 0xc0, 0, 0x90, 69, 127])
    #expect(abs(frequency(gs.render(frames: 4400)) - 880) < 1)
}

@Test func systemExclusivesAndRecovery() throws {
    let s = try Fixture.synth()
    s.send([0x90, 69, 127])
    s.send([0xf0, 0x7f, 0x7f, 4, 1, 0, 0xf8, 0, 0xf7])
    #expect(peak(s.render(frames: 300)) == 0)
    s.send([0xf0, 0x7e, 0x7f, 9, 1, 0xf7])
    #expect(s.activeVoices == 0)
    s.send([0x90, 69, 127])
    #expect(peak(s.render(frames: 300)) > 0.1)
    s.send([0xf0] + [UInt8](repeating: 1, count: 1024) + [0xf7])
    s.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 0x7f, 0, 0, 0xf7]) // Incorrect checksum.
    #expect(s.activeVoices == 1)
    s.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 0x7f, 0, 0x41, 0xf7])
    #expect(s.activeVoices == 0)
}

@Test func instrumentModulatorCanReplaceDefault() throws {
    let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: [[0x0502, 48, 0, 0, 0]])
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    s.send([0x90, 69, 10])
    let quiet = peak(s.render(frames: 1000))
    s.reset()
    s.send([0x90, 69, 120])
    let loud = peak(s.render(frames: 1000))
    #expect(quiet > 0.1)
    #expect(abs(quiet - loud) < 0.01)
}

@Test func loopingExclusiveClassesAndPolyphony() throws {
    let oneShot = try Fixture.synth(Fixture.sf2(zones: [.init(generators: [(53, 0)])]))
    oneShot.send([0x90, 69, 127])
    _ = oneShot.render(frames: 500)
    #expect(oneShot.activeVoices == 0)
    let zone = Fixture.Zone(generators: Fixture.base + [(57, 1), (53, 0)])
    let exclusive = try Fixture.synth(Fixture.sf2(zones: [zone, zone]))
    exclusive.send([0x99, 67, 127])
    _ = exclusive.render(frames: 300)
    exclusive.send([0x99, 68, 127])
    _ = exclusive.render(frames: 300)
    #expect(exclusive.activeVoices == 2)
    let s = try Fixture.synth(polyphony: 2)
    s.send([0x90, 62, 80, 65, 80, 69, 80])
    #expect(s.activeVoices == 2)
    s.send([0x80, 62, 0])
    _ = s.render(frames: 2000)
    #expect(s.activeVoices == 2)
    s.releaseNotes()
    _ = s.render(frames: 2000)
    #expect(s.activeVoices == 0)
}

@Test func integerMixerPreservesOtherChips() throws {
    let s = try Fixture.synth()
    let silence = [Int32](repeating: 1234, count: 512)
    var mix = silence
    mix.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    #expect(mix == silence)
    s.send([0x90, 69, 127])
    let samples = s.render(frames: 256)
    s.reset()
    s.send([0x90, 69, 127])
    mix.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    #expect(mix == samples.map { 1234 + Int32(($0 * 32768).rounded()) })
    var full = [Int32](repeating: .max, count: 512)
    full.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    #expect(full.allSatisfy { $0 > 0 })
}

@Test func cCallerMayFreeBankFirst() throws {
    try Fixture.withFile(Fixture.sf2()) { url in
        let bank = try #require(neiro_bank_open(url.path, nil, 0))
        let synth = try #require(neiro_synth_create(bank, 48000, 16))
        neiro_bank_free(bank)
        defer { neiro_synth_free(synth) }
        for b: UInt8 in [0x90, 69, 127] { neiro_synth_write(synth, b) }
        var pcm = [Float](repeating: 0, count: 960)
        neiro_synth_render(synth, &pcm, 480)
        #expect(peak(pcm) > 0.1)
    }
}

@Test func gsRhythmPartSwitchAndProgramLatch() throws {
    let drum = Fixture.Patch(name: "Kit", bank: 128, program: 0, zones: Fixture.high.zones)
    let variant = Fixture.Patch(name: "Var", bank: 8, program: 0, zones: Fixture.high.zones)
    let s = try Fixture.synth(Fixture.sf2(patches: [Fixture.piano, variant, drum]))
    func noteHz(_ channel: UInt8) -> Double {
        s.send([0x90 | channel, 69, 127])
        let result = frequency(s.render(frames: 4400))
        s.send([0xb0 | channel, 120, 0])
        return result
    }
    s.send([0xb0, 0, 8])
    #expect(abs(noteHz(0) - 440) < 1)
    s.send([0xc0, 0])
    #expect(abs(noteHz(0) - 880) < 1)
    s.reset()
    // GS part 1 is MIDI channel 1, part 0 is MIDI channel 10.
    s.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0x11, 0x15, 1, 0x19, 0xf7])
    s.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0x10, 0x15, 0, 0x1b, 0xf7])
    #expect(abs(noteHz(0) - 880) < 1)
    #expect(abs(noteHz(1) - 440) < 1)
    #expect(abs(noteHz(9) - 440) < 1)
    s.send([0xf0, 0x7e, 0x7f, 9, 1, 0xf7])
    #expect(abs(noteHz(0) - 440) < 1)
    #expect(abs(noteHz(9) - 880) < 1)
}

@Test func defaultModulatorsMatchExplicitSoundFontRoutes() throws {
    // Specifying all ten routes on the instrument overrides the default mask
    // and exercises the generic source operator path in the original order.
    let routes = [
        [0x0502, 48, 960, 0, 0], [0x0102, 8, -2400, 0, 0],
        [0x000d, 6, 50, 0, 0], [0x0081, 6, 50, 0, 0],
        [0x0587, 48, 960, 0, 0], [0x028a, 17, 1000, 0, 0],
        [0x058b, 48, 960, 0, 0], [0x00db, 16, 200, 0, 0],
        [0x00dd, 15, 200, 0, 0], [0x020e, 52, 12700, 0x0010, 0]
    ]
    let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: routes)
    let original = try Fixture.synth(Fixture.sf2(zones: [zone]))
    let compact = try Fixture.synth(Fixture.sf2())
    for n in UInt8(0)...127 {
        let next = 127 - n
        for synth in [original, compact] {
            synth.send([0xb0, 7, n, 11, next, 10, next, 1, n, 91, n, 93, next])
            synth.send([0xd0, n, 0xe0, next, n, 0x90, 69, max(1, n)])
        }
        let expected = original.render(frames: 113)
        #expect(compact.render(frames: 113) == expected)
        for synth in [original, compact] { synth.send([0x80, 69, 0]) }
    }
    let tail = original.render(frames: 4096)
    #expect(compact.render(frames: 4096) == tail)
}
