// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

/// Uses a real output device but leaves the node muted. Run on a Mac with
/// NEIRO_AUDIO_TEST=1 to exercise device scheduling, pause and cancellation.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
func nativePlayback() async throws {
    let bank = try Fixture.bank()
    let song = try MIDIFile(data: Fixture.song)
    let player = MIDIPlayer()
    player.volume = 0
    let task = Task { try await player.play(song, soundFont: bank, tail: 0) }
    try await Task.sleep(for: .milliseconds(180))
    #expect(player.state == .playing)
    player.pause()
    #expect(player.state == .paused)
    try await Task.sleep(for: .milliseconds(120))
    player.resume()
    try await Task.sleep(for: .milliseconds(230))
    #expect(player.currentTime > 0 && player.currentTime < 2)
    player.stop()
    try await task.value
    #expect(player.state == .stopped)
    let short = try MIDIFile(events: [.init(time: 0, bytes: [0x90, 69, 100])], duration: 0.16)
    try await player.play(short, soundFont: bank, tail: 0.04)
    #expect(player.state == .finished)
    #expect(abs(player.currentTime - 0.2) < 0.0001)
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1" &&
    ProcessInfo.processInfo.environment["NEIRO_SF2"] != nil))
func nativeExternalPlayback() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["NEIRO_SF2"])
    let bank = try SoundFont(url: URL(fileURLWithPath: path))
    let file = try MIDIFile(data: Fixture.song)
    let player = MIDIPlayer()
    player.volume = 0
    try await player.play(file, soundFont: bank, tail: 0.1)
    #expect(player.state == .finished)
    #expect(abs(player.currentTime - 2.1) < 0.001)
    let switched = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.gsReset + Wire.select(8, 1, 3) + [0x90, 60, 100]),
        .init(time: 0.2, bytes: Wire.xgOn),
        .init(time: 0.2, bytes: Wire.select(0, 64, 33) + [0x90, 48, 100], port: 1),
        .init(time: 0.3, bytes: [0x99, 38, 100])
    ], duration: 0.4)
    try await player.play(switched, soundFont: bank, tail: 0.1, configuration: .init(profile: .sc88Pro))
    #expect(player.state == .finished)
    #expect(abs(player.currentTime - 0.5) < 0.001)
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
func cancelledOrReplacedPlaybackCannotStopNewSong() async throws {
    let bank = try Fixture.bank()
    let song = try MIDIFile(data: Fixture.song)
    let short = try MIDIFile(events: [.init(time: 0, bytes: [0x90, 65, 99])], duration: 0.18)
    let player = MIDIPlayer()
    player.volume = 0
    let first = Task { try await player.play(song, soundFont: bank) }
    try await Task.sleep(for: .milliseconds(150))
    player.pause()
    try await player.play(short, soundFont: bank, tail: 0)
    try await first.value
    #expect(player.state == .finished)
    #expect(abs(player.currentTime - 0.18) < 0.001)
    let second = Task { try await player.play(song, soundFont: bank) }
    try await Task.sleep(for: .milliseconds(150))
    player.pause()
    second.cancel()
    do {
        try await second.value
        Issue.record("Cancellation must interrupt a paused player.")
    } catch is CancellationError {
        #expect(player.state == .stopped)
        #expect(player.currentTime == 0)
    }
}

/// Exercise the real player while its UI executor cannot run for longer
/// than the complete file queue. Only the test player is muted.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
func filePlaybackKeepsFeedingDuringMainThreadStalls() async throws {
    let bank = try Fixture.bank()
    let song = try MIDIFile(events: [.init(time: 0, bytes: [0x90, 69, 110])], duration: 3)
    let player = MIDIPlayer()
    player.volume = 0
    let play = Task { try await player.play(song, soundFont: bank, tail: 0) }
    defer { player.stop(); play.cancel() }
    for _ in 0..<200 where player.currentTime == 0 {
        try await Task.sleep(for: .milliseconds(10))
    }
    let before = player.currentTime
    try #require(before > 0)
    // Synchronous by design. This is not a sleep on the rendering thread.
    func blockUI() { Thread.sleep(forTimeInterval: 0.42) }
    blockUI()
    try await Task.sleep(for: .milliseconds(65))
    #expect(player.currentTime - before > 0.33)
    player.stop()
    try await play.value
    #expect(player.state == .stopped)
    #expect(player.currentTime == 0)
}
