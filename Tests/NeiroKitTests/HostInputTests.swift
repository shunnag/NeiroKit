// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func hostSynth(_ profile: MIDIProfile = .gm) throws -> Synthesizer {
    try Synthesizer(soundFont: Fixture.bank(), sampleRate: 44_000, polyphony: 64,
                    configuration: .init(profile: profile))
}

@Test func hostMessagesMatchCompleteWireMessagesOnBothPorts() throws {
    for profile in [MIDIProfile.gm, .sc88Pro, .xg, .xgLite] {
        let host = try hostSynth(profile), wire = try hostSynth(profile)
        for port in MIDIPort.allCases {
            for channel: UInt8 in [0, 3, 15] {
                for (kind, a, b): (UInt8, UInt8, UInt8) in [
                    (0xc0, 0, 0), (0xb0, 7, 108), (0x90, 69, 124), (0xa0, 69, 29),
                    (0xd0, 83, 0), (0xe0, 4, 66), (0xb0, 64, 127), (0x80, 69, 33),
                    (0xb0, 64, 0), (0x90, 65, 114), (0x90, 65, 0)
                ] {
                    let status = kind | channel
                    try #require(host.sendChannelMessage(status, a, b, port: port))
                    wire.send(kind == 0xc0 || kind == 0xd0 ? [status, a] : [status, a, b], port: port)
                    #expect(host.render(frames: 97) == wire.render(frames: 97))
                }
            }
        }
        #expect(host.activeVoices == wire.activeVoices)
    }
}

@Test func hostKeysCanResumeInsideSysExWithoutPoisoningRunningStatus() throws {
    let source = try hostSynth()
    source.send([0xc0, 0, 0xb0, 64, 127, 0x90, 69, 112, 0x80, 69, 0])
    _ = source.render(frames: 1_024)
    try #require(source.activeVoices > 0)
    source.send([0xf0, 0x7f, 0x7f, 4, 1, 0])
    source.send([0x92, 64, 117, 69, 0xf8], port: .b)
    let saved = try source.snapshot()
    let s = try hostSynth()
    try s.restore(saved)
    #expect(s.activeVoices == 0)
    try #require(s.sendChannelMessage(0x90, 69, 112))
    try #require(s.sendChannelMessage(0x80, 69))
    try #require(s.sendChannelMessage(0xb2, 10, 96, port: .b))
    s.send(100, port: .b)
    #expect(s.activeVoices == 2)
    #expect(peak(s.render(frames: 1_024)) > 0)
    s.send([0, 0xf7])
    #expect(peak(s.render(frames: 512)) == 0)
}

@Test func hostInputPreservesPendingDataAfterSavingAndRestoringAgain() throws {
    let a = try hostSynth(.xg), b = try hostSynth(.xg)
    a.send([0xb1, 7, 94, 10])
    a.send([0xf0, 0x43, 0x10, 0x4c, 8, 0], port: .b)
    try #require(a.sendChannelMessage(0xc1, 0))
    try #require(a.sendChannelMessage(0x90, 69, 127, port: .b))
    let saved = try a.snapshot()
    try b.restore(saved)
    b.send(37)
    b.send([0x0b, 65, 0xf7], port: .b)
    let control = try hostSynth(.xg)
    control.send([0x90, 69, 127, 0xb0, 120, 0], port: .b)
    control.send([0xc1, 0, 0xb1, 7, 94, 10, 37])
    control.send(Wire.xg([8, 0, 0x0b, 65]), port: .b)
    #expect(try control.snapshot() == b.snapshot())
}

@Test func hostInputLeavesTheMonitoredPortTimeoutAlone() throws {
    let s = try hostSynth()
    s.send([0xfe, 0x90, 69, 125])
    _ = s.render(frames: 13_200)
    #expect(s.activeVoices == 1)
    try #require(s.sendChannelMessage(0xb0, 7, 102))
    try #require(s.sendChannelMessage(0x90, 67, 100, port: .b))
    _ = s.render(frames: 1)
    #expect(s.activeVoices == 1)
    s.send([0xb0, 120, 0], port: .b)
    #expect(s.activeVoices == 0)
}

@Test func hostInputHonorsPartRoutingAndReceiveSwitches() throws {
    let s = try hostSynth(.xg)
    s.send(Wire.xg([8, 0, 4, 16]) + Wire.xg([8, 17, 4, 16]) + Wire.xg([8, 16, 4, 0]))
    try #require(s.sendChannelMessage(0x90, 69, 109, port: .b))
    #expect(s.activeVoices == 2)
    try #require(s.sendChannelMessage(0xb0, 120, 0, port: .b))
    #expect(s.activeVoices == 0)
    s.send(Wire.xg([8, 0, 0x35, 0]))
    try #require(s.sendChannelMessage(0x90, 69, 109, port: .b))
    #expect(s.activeVoices == 1)
}

@Test func invalidHostInputDoesNotChangeTheSynthOrInterruptAByteStream() throws {
    let s = try hostSynth()
    s.send([0x90, 69, 101, 65])
    let previous = try s.snapshot()
    for byte: UInt8 in 0...255 {
        if byte < 0x80 || byte >= 0xf0 { #expect(!s.sendChannelMessage(byte, 0, 0)) }
        if byte >= 128 {
            #expect(!s.sendChannelMessage(0x90, byte, 100))
            #expect(!s.sendChannelMessage(0xe0, 64, byte))
        }
    }
    #expect(!s.sendChannelMessage(0xc0, 1, 1))
    #expect(!s.sendChannelMessage(0xdf, 1, 1))
    #expect(try s.snapshot() == previous)
    #expect(s.activeVoices == 1)
    s.send(111)
    #expect(s.activeVoices == 2)
}
