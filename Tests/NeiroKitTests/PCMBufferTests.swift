// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
import NeiroCore
import NeiroKit
import Testing

private func stereo(_ interleaved: Bool, capacity: AVAudioFrameCount = 257,
                    rate: Double = 44_000, channels: AVAudioChannelCount = 2,
                    format: AVAudioCommonFormat = .pcmFormatFloat32) throws -> AVAudioPCMBuffer {
    let fmt = try #require(AVAudioFormat(commonFormat: format, sampleRate: rate,
                                        channels: channels, interleaved: interleaved))
    return try #require(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: capacity))
}

private func interleave(_ buffer: AVAudioPCMBuffer) -> [Float] {
    let count = Int(buffer.frameLength)
    let planes = buffer.floatChannelData!
    if buffer.format.isInterleaved { return Array(UnsafeBufferPointer(start: planes[0], count: 2 * count)) }
    return (0..<count).flatMap { [planes[0][$0], planes[1][$0]] }
}

private func notes(_ synth: Synthesizer) {
    synth.send(Wire.gs([0, 0, 127, 1]))
    let a: [UInt8] = [0xb0, 10, 16, 0x90, 69, 127]
    let b: [UInt8] = [0xb0, 10, 112, 0x90, 72, 100]
    a.withUnsafeBufferPointer { synth.send($0) }
    b.withUnsafeBufferPointer { synth.send($0, port: .b) }
}

@Test(arguments: [false, true])
func floatOutputReplacesAndAddsWithoutChangingTheClock(interleaved: Bool) throws {
    let actual = try Fixture.synth(), reference = try Fixture.synth()
    notes(actual)
    notes(reference)
    let buffer = try stereo(interleaved)
    for n: AVAudioFrameCount in [0, 1, 63, 64, 65, 257] {
        try actual.render(into: buffer, frames: n)
        #expect(buffer.frameLength == n)
        let expected = reference.render(frames: Int(n))
        #expect(interleave(buffer) == expected)
        let added = reference.render(frames: Int(n))
        try actual.mix(into: buffer)
        #expect(buffer.frameLength == n)
        let result = interleave(buffer)
        let sum = zip(expected, added).map(+)
        #expect(zip(result, sum).allSatisfy { abs($0 - $1) < 0.000001 })
    }
    #expect(actual.render(frames: 17) == reference.render(frames: 17))
}

@Test(arguments: [false, true])
func fileBufferHonorsEventsAndEndOfSong(interleaved: Bool) throws {
    let file = try MIDIFile(events: [
        .init(time: 3 / 44_000, bytes: [0xb0, 10, 0, 0x90, 69, 127]),
        .init(time: 67 / 44_000, bytes: [0xb0, 10, 127, 0x90, 72, 110], port: 1),
        .init(time: 131 / 44_000, bytes: [0x80, 69, 0])
    ], duration: 279 / 44_000)
    let player = try MIDIRenderer(file: file, soundFont: Fixture.bank(), sampleRate: 44_000, tail: 0)
    var expected = [Float](repeating: .nan, count: 600)
    let valid = expected.withUnsafeMutableBufferPointer { player.render(into: $0) }
    #expect(valid == 279)
    #expect(expected[558...].allSatisfy { $0 == 0 })
    #expect(peak(expected) > 0.01 && peak(expected, channel: 1) > 0.01)
    player.rewind()
    let output = try stereo(interleaved)
    #expect(try player.render(into: output, frames: 128) == 128)
    var result = interleave(output)
    #expect(try player.render(into: output) == 151)
    #expect(output.frameLength == 151)
    result += interleave(output)
    #expect(result == Array(expected.prefix(558)))
    #expect(try player.render(into: output) == 0)
    #expect(output.frameLength == 0)
    #expect(player.isFinished)

    player.rewind()
    var left = [Float](repeating: .nan, count: 300), right = left
    let count = left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in player.render(left: l, right: r) }
    }
    #expect(count == 279)
    let combined = zip(left, right).flatMap { [$0, $1] }
    #expect(combined == expected)
}

@Test func invalidAudioBufferDoesNotAdvanceOrResize() throws {
    let synth = try Fixture.synth(), control = try Fixture.synth()
    notes(synth)
    notes(control)
    let renderer = try MIDIRenderer(file: MIDIFile(data: Fixture.song), soundFont: synth.soundFont, sampleRate: 44_000)
    for buffer in try [stereo(false, rate: 48_000), stereo(true, channels: 1), stereo(false, format: .pcmFormatInt16)] {
        buffer.frameLength = 8
        #expect(throws: NeiroError.self) { try synth.render(into: buffer) }
        #expect(throws: NeiroError.self) { try synth.mix(into: buffer) }
        #expect(throws: NeiroError.self) { try renderer.render(into: buffer) }
        #expect(buffer.frameLength == 8)
    }
    let small = try stereo(false, capacity: 7)
    #expect(throws: NeiroError.self) { try synth.render(into: small, frames: 8) }
    #expect(throws: NeiroError.self) { try renderer.render(into: small, frames: 8) }
    #expect(renderer.position == 0)
    #expect(synth.render(frames: 64) == control.render(frames: 64))
}

@Test func missingPlaneDoesNotAdvanceOrOverwriteTheOtherChannel() throws {
    try Fixture.withFile(Fixture.sf2()) { url in
        let bank = try #require(neiro_bank_open(url.path, nil, 0))
        defer { neiro_bank_free(bank) }
        let synth = try #require(neiro_synth_create(bank, 44_000, 16))
        defer { neiro_synth_free(synth) }
        let message: [UInt8] = [0x90, 69, 127]
        neiro_synth_send(synth, message, message.count)
        var samples = [Float](repeating: 2, count: 128)
        neiro_synth_render_planar(synth, &samples, nil, 64)
        neiro_synth_mix_planar(synth, nil, &samples, 64)
        #expect(samples.allSatisfy { $0 == 2 })
        neiro_synth_render(synth, &samples, 64)
        let control = try Fixture.synth()
        control.send(message)
        #expect(samples == control.render(frames: 64))
    }
}
