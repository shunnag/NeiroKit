// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

/// A 100-sample burst isolates the wet signal from the original note.
/// The chorus should arrive first, followed by a longer room response.
@Test func effectSendsAndTailReset() throws {
    let burst = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    let dry = try Fixture.synth(burst)
    dry.send([0x90, 69, 127])
    let reference = dry.render(frames: 100)
    #expect(peak(reference) > 0.1)
    #expect(peak(dry.render(frames: 4096)) == 0)

    let chorus = try Fixture.synth(burst)
    chorus.send([0xb0, 93, 127, 0x90, 69, 127])
    #expect(chorus.render(frames: 100) == reference)
    let echo = chorus.render(frames: 1100)
    #expect(chorus.activeVoices == 0)
    #expect(peak(echo) > 0.005)
    #expect(peak(echo, channel: 1) > 0.005)
    #expect(peak(chorus.render(frames: 4096)) == 0)

    let room = try Fixture.synth(burst)
    room.send([0xb0, 91, 127, 0x90, 69, 127])
    #expect(room.render(frames: 100) == reference)
    #expect(peak(room.render(frames: 1100)) == 0)
    #expect(room.activeVoices == 0)
    #expect(peak(room.render(frames: 4096)) > 0.002)
    room.reset()
    #expect(room.render(frames: 4096).allSatisfy { $0 == 0 })
}

@Test func modulationAndEffectsAreIndependentOfRenderBlockSize() throws {
    let a = try Fixture.synth(), b = try Fixture.synth()
    for synth in [a, b] {
        synth.send([0x90, 69, 127, 76, 80])
        _ = synth.render(frames: 237)
        synth.send([0xb0, 1, 75, 91, 100, 93, 110, 0xd0, 25])
    }
    let chunks = [7, 1, 1024, 3, 129, 97, 256, 4095, 8192]
    let expected = a.render(frames: chunks.reduce(0, +))
    let actual = chunks.flatMap { b.render(frames: $0) }
    #expect(actual.elementsEqual(expected))
    #expect(actual.allSatisfy { $0.isFinite })
    let stereo = stride(from: 0, to: actual.count, by: 2).contains { abs(actual[$0] - actual[$0 + 1]) > 0.001 }
    #expect(stereo)
}

@Test func chorusJoinsAnExistingRoomAtTheSamePhaseAndRingsOutAfterItsSendStops() throws {
    let burst = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    let room = try Fixture.synth(burst)
    let early = try Fixture.synth(burst)
    let dry = try Fixture.synth(burst)
    // Only the reference runs the chorus on the first note. Its feedback
    // and send to reverb are zero, so after a full revolution the lines
    // are identical, except for a possible clock or wrapping error.
    early.send([0xb0, 93, 127])
    for synth in [early, room, dry] {
        synth.send([0xb0, 91, 100, 0x90, 69, 127])
        _ = synth.render(frames: 12_349)
    }
    for synth in [early, room] { synth.send([0xb0, 93, 127]) }
    for synth in [early, room, dry] {
        synth.send([0x90, 69, 122])
        _ = synth.render(frames: 100)
        synth.send([0xb0, 93, 0])
    }
    let reference = early.render(frames: 4096)
    let result = [1, 17, 64, 77, 3937].flatMap { room.render(frames: $0) }
    #expect(result.elementsEqual(reference))
    #expect(!result.elementsEqual(dry.render(frames: 4096)))
    #expect(room.activeVoices == 0)
}

@Test func masterVolumeAndResetPreserveHostGain() throws {
    let s = try Fixture.synth()
    s.setGain(0.25)
    s.send([0x90, 69, 127])
    let level = peak(s.render(frames: 1000))
    #expect(level > 0.05)
    s.send([0xf0, 0x7f, 0x7f, 4, 1, 0, 64, 0xf7])
    #expect(abs(peak(s.render(frames: 1000)) / level - 0.5) < 0.001)
    s.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 4, 0, 0x3c, 0xf7])
    #expect(peak(s.render(frames: 1000)) == 0)
    s.reset()
    s.send([0x90, 69, 127])
    #expect(peak(s.render(frames: 1000)) == level)
}
