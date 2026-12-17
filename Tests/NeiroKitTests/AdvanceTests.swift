// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

@Test func skipPreservesModulationLoopsPedalsAndVoiceLifetimes() throws {
    let zones = [Fixture.Zone(generators: Fixture.base + [
        (5, 60), (7, 80), (13, 9), (21, -32768), (25, -32768), (26, -2400), (53, 0)
    ])]
    let data = Fixture.sf2(zones: zones)
    let audible = try Fixture.synth(data), skipped = try Fixture.synth(data)
    func send(_ bytes: [UInt8]) {
        audible.send(bytes)
        skipped.send(bytes)
    }
    func compare(after frames: Int) {
        _ = audible.render(frames: frames)
        skipped.advance(frames: frames)
        #expect(audible.activeVoices == skipped.activeVoices)
        let a = audible.render(frames: 400)
        let b = skipped.render(frames: 400)
        if frames > 0 { #expect(b[0] == 0 && b[1] == 0) }
        #expect(a.dropFirst(176) == b.dropFirst(176))
    }
    send([0xb0, 1, 89, 64, 127, 0x90, 64, 127, 72, 127])
    compare(after: 123)
    send([0xe0, 0, 78, 0x80, 64, 0])
    compare(after: 4161)
    #expect(skipped.activeVoices == 2)
    send([0xb0, 64, 0])
    compare(after: 84)
    compare(after: 777)
    #expect(skipped.activeVoices == 1)
    send([0x80, 72, 0])
    compare(after: 1_000)
    #expect(skipped.activeVoices == 0)
    neiro_synth_advance(nil, 12)
}

@Test func zeroAdvanceIsNoOpAndNonLoopingSampleStops() throws {
    let data = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    let a = try Fixture.synth(data), b = try Fixture.synth(data)
    for s in [a, b] { s.send([0x90, 69, 127]) }
    b.advance(frames: 0)
    #expect(a.render(frames: 27) == b.render(frames: 27))
    for n in [72, 1, 1] {
        b.advance(frames: n)
        _ = a.render(frames: n)
        #expect(a.activeVoices == b.activeVoices)
    }
    #expect(b.activeVoices == 0)
}

@Test func skipDropsOldEffectTailsWithoutStartingNewVoices() throws {
    let s = try Fixture.synth()
    s.send([0xb0, 91, 127, 93, 127, 0x90, 69, 127])
    _ = s.render(frames: 5200)
    s.releaseNotes()
    _ = s.render(frames: 700)
    #expect(s.activeVoices == 0)
    #expect(peak(s.render(frames: 512)) > 0)
    s.advance(frames: 1)
    #expect(s.activeVoices == 0)
    #expect(peak(s.render(frames: 10_000)) == 0)
}

@Test func rendererSkipObservesProgramChangesAndTheEndOfTheFile() throws {
    let file = try MIDIFile(data: Fixture.song)
    let a = try MIDIRenderer(file: file, soundFont: Fixture.bank(), sampleRate: 44_000, tail: 0.1)
    let b = try MIDIRenderer(file: file, soundFont: a.synthesizer.soundFont, sampleRate: 44_000, tail: 0.1)
    #expect(b.advance(frames: 0) == 0)
    var reference = [Float](repeating: 0, count: 55_000)
    _ = reference.withUnsafeMutableBufferPointer { a.render(into: $0) }
    #expect(b.advance(frames: 27_500) == 27_500)
    #expect(a.position == b.position)
    #expect(a.synthesizer.selection() == b.synthesizer.selection())
    var x = [Float](repeating: 0, count: 1024), y = x
    _ = x.withUnsafeMutableBufferPointer { a.render(into: $0) }
    _ = y.withUnsafeMutableBufferPointer { b.render(into: $0) }
    #expect(x.dropFirst(176) == y.dropFirst(176))
    let remaining = b.totalFrames - b.position
    #expect(b.advance(frames: Int.max) == remaining)
    #expect(b.isFinished && b.synthesizer.activeVoices == 0)
    #expect(b.advance(frames: 1) == 0)
}
