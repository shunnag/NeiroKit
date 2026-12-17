// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let piano = SoundFontAddress(bank: 0, program: 0)
private let high = SoundFontAddress(bank: 0, program: 1)

private func time(_ frame: Int) -> UInt64 {
    AVAudioTime.hostTime(forSeconds: 10 + Double(frame) / 48_000)
}

private func block(_ live: LiveInstrument, frames: Int = 64, start: UInt64 = 0) -> [Float] {
    var pcm = [Float](repeating: .nan, count: frames * 2)
    pcm.withUnsafeMutableBufferPointer { live.render(into: $0, at: start) }
    return pcm
}

@Test func liveSchedulingTracksFramesNotBufferBoundaries() throws {
    let font = try Fixture.bank(Fixture.sf2(depth: 24))
    let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: font)
    // Reverse time order, simultaneous messages, and an exact boundary.
    #expect(live.send(0xb0, 120, 0, at: time(128)))
    #expect(live.send(0x90, 69, 127, at: time(37)))
    #expect(live.send(0x90, 72, 111, at: time(37)))
    #expect(live.send(0xb0, 7, 101, at: time(25)))
    let a = block(live, start: time(0))
    let b = block(live, start: time(64))
    let c = block(live, start: time(128))
    var expected = ref.render(frames: 25)
    ref.send([0xb0, 7, 101])
    expected += ref.render(frames: 12)
    ref.send([0x90, 69, 127, 72, 111])
    expected += ref.render(frames: 91)
    #expect(a + b == expected)
    #expect(peak(a) > 0)
    #expect(c.allSatisfy { $0 == 0 })
    #expect(live.overruns == 0)
}

@Test func liveFutureEventsNeverBlockImmediateOrLateNotes() throws {
    let font = try Fixture.bank()
    let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: font)
    #expect(live.send(0xb0, 120, 0, at: time(10_000)))
    _ = block(live, start: time(0))
    #expect(live.send(0x90, 60, 100, at: time(31)))
    #expect(live.send(0x90, 69, 107))
    var left = [Float](repeating: .nan, count: 83), right = left
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            live.render(left: l, right: r, at: time(64))
        }
    }
    ref.send([0x90, 60, 100, 69, 107])
    let expected = ref.render(frames: 83)
    #expect(zip(left, right).flatMap { [$0, $1] } == expected)
    #expect(peak(expected) > 0)
    live.panic()
    #expect(live.send(0x90, 70, 110))
    #expect(peak(block(live, start: time(10_000))) > 0)
}

@Test func liveFixedPresetAndProgramSelection() throws {
    let ready = try Fixture.bank().preparing([piano, high])
    let fixed = try LiveInstrument(prepared: ready, sampleRate: 44_000, fixedPreset: high)
    let normal = try LiveInstrument(prepared: ready, sampleRate: 44_000)
    for s in [fixed, normal] {
        #expect(s.send(0xc0, 0, port: .b))
        #expect(s.send(0x90, 69, 127, port: .b))
    }
    #expect(abs(frequency(block(fixed, frames: 4_400)) - 880) < 1)
    #expect(abs(frequency(block(normal, frames: 4_400)) - 440) < 1)
    fixed.panic()
    #expect(fixed.send(0x99, 69, 127))
    #expect(abs(frequency(block(fixed, frames: 4_400)) - 880) < 1)
    normal.panic()
    #expect(normal.send(0xc0, 1, at: time(0)))
    #expect(normal.send(0x90, 69, 127, at: time(0)))
    #expect(abs(frequency(block(normal, frames: 4_400, start: time(0))) - 880) < 1)
}

@Test func liveOverflowStopsNotesAndAllowsRecovery() throws {
    let live = try LiveInstrument(soundFont: Fixture.bank(), preset: piano, sampleRate: 48_000)
    #expect(live.send(0x90, 69, 125))
    #expect(peak(block(live)) > 0)
    for _ in 0..<1024 { try #require(live.send(0xb0, 1, 1)) }
    #expect(!live.send(0x80, 69))
    #expect(live.overruns == 1)
    #expect(block(live).allSatisfy { $0 == 0 })
    #expect(live.send(0x90, 61, 127))
    #expect(peak(block(live)) > 0)
    // Future events use a separate fixed-size calendar.
    for _ in 0..<1024 { try #require(live.send(0x90, 69, 110, at: time(8_000))) }
    _ = block(live, start: time(0))
    #expect(live.send(0x80, 61))
    #expect(block(live, start: time(64)).allSatisfy { $0 == 0 })
    #expect(live.overruns == 2)
    #expect(block(live, start: time(8_000)).allSatisfy { $0 == 0 })
}

@Test func liveRequiresPreparedSamplesAndValidInput() throws {
    let font = try Fixture.bank()
    let ready = try font.preparing([piano])
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: font, sampleRate: 48_000) }
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: ready, sampleRate: .nan) }
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: high) }
    #expect(throws: NeiroError.self) {
        try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: piano,
                           configuration: .init(profile: .xg))
    }
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
    #expect(!live.send(0x01, 0))
    #expect(!live.send(0xf0, 0))
    #expect(!live.send(0x80, 0x80))
    #expect(!live.send(0x90, 0, 128))
    #expect(live.overruns == 0)
    #expect(neiro_live_retain(nil) == nil)
    #expect(neiro_live_send(nil, 0, 0x90, 60, 80, 0) == 0)
    #expect(neiro_live_create(nil, nil, nil) == nil)
    neiro_live_panic(nil)
    neiro_live_free(nil)
}
