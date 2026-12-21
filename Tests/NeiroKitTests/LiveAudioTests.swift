// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Foundation
import NeiroKit
import Testing

private func instrument() throws -> LiveInstrument {
    try LiveInstrument(soundFont: Fixture.bank(), preset: .init(bank: 0, program: 0), sampleRate: 48_000)
}

private func submit(_ input: [[UInt32]], to live: LiveInstrument,
                    proto: MIDIProtocolID = ._1_0, group: UInt8? = nil) -> Int {
    var events = MIDIEventList()
    return withUnsafeMutablePointer(to: &events) { list in
        var packet = MIDIEventListInit(list, proto)
        for (i, words) in input.enumerated() {
            packet = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, packet,
                                      UInt64(100 + i), words.count, words)
        }
        return live.receive(list, group: group)
    }
}

@Test func coreMIDIPacketsRespectGroupsMessageLengthsAndProtocol() throws {
    let live = try instrument()
    let messages: [[UInt32]] = [
        [0x30900001, 0x20904a7f], // The second word is part of a SysEx UMP.
        [0x20903c64, 0x2190457f, 0x21b00764],
        [0x21904b5f],
    ]
    #expect(submit(messages, to: live, group: 1) == 3)
    #expect(submit(messages, to: live, group: 16) == 0)
    #expect(submit([[0x40903c00, 0xffff0000]], to: live, proto: ._2_0) == 0)
    let ref = try Synthesizer(soundFont: Fixture.bank())
    ref.send([0x90, 69, 127, 0xb0, 7, 100, 0x90, 75, 95])
    var pcm = [Float](repeating: .nan, count: 128)
    pcm.withUnsafeMutableBufferPointer { live.render(into: $0) }
    #expect(pcm == ref.render(frames: 64))
    #expect(submit(messages, to: live) == 4)
    #expect(throws: NeiroError.self) { try live.makeMIDIInputPort(client: 0, group: 16) }
}

@Test func sourceNodeRendersTheFirstQuantumAndRetainsTheInstrument() throws {
    // The node outlives the Swift owner. Manual rendering never opens a device.
    func node() throws -> (AVAudioSourceNode, AVAudioFormat) {
        let live = try instrument()
        #expect(live.send(0x90, 69, 127))
        return (live.makeSourceNode(), live.audioFormat)
    }
    let (source, format) = try node()
    let engine = AVAudioEngine()
    #expect(format.sampleRate == 48_000)
    #expect(!format.isInterleaved)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 64)
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    engine.prepare()
    try engine.start()
    defer { engine.stop() }
    let ref = try Synthesizer(soundFont: Fixture.bank())
    ref.send([0x90, 69, 127])
    for frames: AVAudioFrameCount in [32, 64, 37, 64] {
        let result = try engine.renderOffline(frames, to: buffer)
        #expect(result == .success)
        #expect(buffer.frameLength == frames)
        let channels = try #require(buffer.floatChannelData)
        let pcm = (0..<Int(frames)).flatMap { [channels[0][$0], channels[1][$0]] }
        #expect(peak(pcm) > 0)
        let expected = ref.render(frames: Int(frames))
        #expect(zip(pcm, expected).allSatisfy { abs($0 - $1) < 0.000001 })
    }
}

#if os(macOS)
private enum TestInput {
    // Retain a single test client until exit, including repeated test runs.
    static let client: MIDIClientRef? = {
        var client = MIDIClientRef()
        guard MIDIClientCreateWithBlock("NeiroKit Tests" as CFString, &client, nil) == noErr else { return nil }
        return client
    }()
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
func privateCoreMIDISourcePlaysThroughAnInputPort() async throws {
    let client = try #require(TestInput.client)
    var source = MIDIEndpointRef()
    try #require(MIDISourceCreateWithProtocol(client, "Local Test" as CFString, ._1_0, &source) == noErr)
    defer { MIDIEndpointDispose(source) }
    try #require(MIDIObjectSetIntegerProperty(source, kMIDIPropertyPrivate, 1) == noErr)
    var hidden: Int32 = 0
    try #require(MIDIObjectGetIntegerProperty(source, kMIDIPropertyPrivate, &hidden) == noErr)
    try #require(hidden == 1)
    let live = try instrument()
    let input = try live.makeMIDIInputPort(client: client, group: 6)
    defer { MIDIPortDispose(input) }
    try #require(MIDIPortConnectSource(input, source, nil) == noErr)
    defer { MIDIPortDisconnectSource(input, source) }

    var list = MIDIEventList()
    let result = withUnsafeMutablePointer(to: &list) { events in
        let cursor = MIDIEventListInit(events, ._1_0)
        var note: UInt32 = 0x2690457f
        _ = MIDIEventListAdd(events, MemoryLayout<MIDIEventList>.size, cursor, mach_absolute_time(), 1, &note)
        return MIDIReceivedEventList(source, events)
    }
    try #require(result == noErr)
    var pcm = [Float](repeating: 0, count: 128)
    for _ in 0..<100 {
        pcm.withUnsafeMutableBufferPointer { live.render(into: $0) }
        if peak(pcm) > 0 { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(peak(pcm) > 0)
    #expect(live.overruns == 0)
}
#endif

@Test func optionalSourceLimiterBoundsChordsWithoutLookahead() throws {
    let live = try LiveInstrument(soundFont: Fixture.bank(), preset: .init(bank: 0, program: 0),
                                  sampleRate: 48_000, gain: 8)
    #expect(live.lastRenderFrameCount == 0)
    let source = live.makeSourceNode(limiting: true)
    let engine = AVAudioEngine()
    let format = live.audioFormat
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 64)
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    try engine.start()
    defer { engine.stop() }
    let ref = try Synthesizer(soundFont: Fixture.bank())
    ref.setGain(8)
    for key: UInt8 in [60, 64, 67] {
        #expect(live.send(0x90, key, 127))
        ref.send([0x90, key, 127])
    }
    let raw = ref.render(frames: 64)
    #expect(peak(raw) > 1)
    let status = try engine.renderOffline(64, to: buffer)
    #expect(status == .success)
    #expect(live.lastRenderFrameCount == 64)
    let channels = try #require(buffer.floatChannelData)
    let pcm = (0..<64).flatMap { [channels[0][$0], channels[1][$0]] }
    #expect(pcm.allSatisfy { abs($0) <= 1 })
    #expect(peak(pcm) > 0.99)
    #expect(raw.firstIndex { abs($0) > 0.001 } == pcm.firstIndex { abs($0) > 0.001 })
    live.panic()
    #expect(try engine.renderOffline(37, to: buffer) == .success)
    #expect(live.lastRenderFrameCount == 37)
}
