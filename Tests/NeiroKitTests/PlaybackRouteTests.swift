// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
@testable import NeiroKit
import Testing

@Test func outputReplayPreservesUnpresentedBlocks() {
    let block = PlaybackTiming.frames
    var queue = PlaybackHistory<Int>()
    for i in 1...5 { queue.append(end: i * block, buffer: i) }
    #expect(queue.replay() == nil)
    // At 48 kHz a 50 ms delay includes the last complete block and
    // a fraction of the previous block, which must also be retained.
    queue.rendered(end: block * 3, latency: 0.05, rate: 48_000)
    #expect(queue.presentedThrough == 3 * block - 2400)
    queue.rewind()
    #expect(queue.replay()?.buffer == 2)
    #expect(queue.replay()?.buffer == 3)
    // Lose another output with a shorter latency in the middle of replay.
    queue.rendered(end: block * 2, latency: 0, rate: 48_000)
    queue.rewind()
    #expect(queue.replay()?.buffer == 3)
    let previous = queue.presentedThrough
    queue.rendered(end: 3 * block, latency: 1, rate: 48_000)
    #expect(queue.presentedThrough == previous)
    #expect(queue.replay()?.buffer == 4)
    #expect(queue.replay()?.buffer == 5)
    #expect(queue.replay() == nil)
    queue.append(end: 5 * block + 17, buffer: 6)
    queue.rendered(end: 5 * block, latency: .nan, rate: 48_000)
    queue.rewind()
    #expect(queue.replay()?.end == 5 * block + 17)
    #expect(queue.replay() == nil)
}

@Test func resumeInsideAStereoBlockKeepsEachSample() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let frames = PlaybackTiming.frames
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    buffer.frameLength = AVAudioFrameCount(frames)
    let channels = try #require(buffer.floatChannelData)
    for i in 0..<frames {
        channels[0][i] = Float(i + 1) / Float(frames)
        channels[1][i] = -channels[0][i]
    }
    for n in [1, 60, 480, 2047, 2048, 4096] {
        let tail = try buffer.playbackSuffix(n)
        let pcm = try #require(tail.floatChannelData)
        let count = min(frames, n)
        #expect(Int(tail.frameLength) == count)
        #expect((tail === buffer) == (n >= frames))
        for i in 0..<2 {
            let observed = UnsafeBufferPointer(start: pcm[i], count: count)
            let expected = UnsafeBufferPointer(start: channels[i] + (frames - count), count: count)
            #expect(observed.elementsEqual(expected))
        }
    }
    #expect(throws: NeiroError.self) { try buffer.playbackSuffix(0) }
    #expect(Int(buffer.frameLength) == frames)
}

@Test func flushedCallbacksCannotSkipScheduledAudio() {
    let block = PlaybackTiming.frames
    let frames = PlaybackTiming.depth * block
    for start in [0, 14_276, 48_000 * 3600] {
        // A restarted engine can report every outstanding buffer as rendered.
        let clock: AVAudioFramePosition = 14_336
        for end in stride(from: 16_384, through: 14_336 + frames, by: block) {
            #expect(PlaybackTiming.confirmed(end: start + end, start: start,
                                              playerTime: clock) == start + 14_336)
        }
        #expect(PlaybackTiming.confirmed(end: start + 60, start: start, playerTime: 256) == start + 60)
        #expect(PlaybackTiming.confirmed(end: start + block, start: start, playerTime: .min) == start)
        #expect(PlaybackTiming.confirmed(end: start + block, start: start, playerTime: nil) == start)
        #expect(PlaybackTiming.confirmed(end: start + frames * 8, start: start,
                                          playerTime: nil) == start + frames * 7)
        #expect(PlaybackTiming.confirmed(end: start + block, start: start, playerTime: .max) == start + block)
    }
}

@Test func repeatedRouteChangesKeepHistoryBounded() {
    let block = PlaybackTiming.frames
    let depth = PlaybackTiming.depth
    let rate = 48_000.0
    let maxHistory = depth + Int(ceil(2 * rate / Double(block)))
    for delay in [0, 0.00125, 0.16, 2, Double.greatestFiniteMagnitude] {
        var history = PlaybackHistory<Int>()
        var rendered = 0, scheduled = 0
        for _ in 0..<20 {
            history.rewind()
            var last = rendered - history.pending.count
            for _ in 0..<depth + 75 {
                if let saved = history.replay() {
                    #expect(saved.buffer == last + 1)
                    scheduled = saved.buffer
                } else {
                    rendered += 1
                    scheduled = rendered
                    history.append(end: scheduled * block, buffer: scheduled)
                }
                last = scheduled
                #expect(history.pending.count <= maxHistory)
                let finished = scheduled - depth + 1
                if finished > 0 {
                    history.rendered(end: finished * block, latency: delay, rate: rate)
                }
            }
        }
    }
}

#if os(macOS)
@Test func concurrentOutputObserversReleaseTheirCallbacks() async {
    let listeners = OutputSubscriptions()
    let (changes, signal) = AsyncStream<Int>.makeStream()
    final class Owner: Sendable { func value() -> Int { 1 } }
    weak var reference: Owner?
    let removeFirst: @Sendable () -> Void
    do {
        let player = Owner()
        reference = player
        removeFirst = listeners.add(device: 42) { signal.yield(player.value()) }
    }
    let removeSecond = listeners.add(device: 77) { signal.yield(2) }
    #expect(reference != nil)
    listeners.refresh { 77 }
    removeFirst()
    #expect(reference == nil)
    listeners.refresh { 77 }
    listeners.refresh { nil }
    removeSecond()
    listeners.refresh { Issue.record("Should not read the device while idle."); return nil }
    signal.finish()
    var observed = [Int]()
    for await value in changes { observed.append(value) }
    #expect(observed == [1, 2])
}
#elseif os(iOS)
@Test func onlyLosingAnOutputRequestsAPause() async throws {
    let center = NotificationCenter()
    let session = AVAudioSession.sharedInstance()
    let (events, signal) = AsyncStream<Void>.makeStream()
    let remove = try PlaybackRoute.observe(center: center) { signal.yield(()) }
    func post(_ reason: AVAudioSession.RouteChangeReason) {
        center.post(name: AVAudioSession.routeChangeNotification, object: session,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue])
    }
    post(.newDeviceAvailable)
    post(.override)
    post(.oldDeviceUnavailable)
    remove()
    post(.oldDeviceUnavailable)
    signal.finish()
    var count = 0
    for await _ in events { count += 1 }
    #expect(count == 1)
}
#endif

/// The device tests only stop their own muted engine. They never change
/// the default device, hardware volume, sample rate or shared buffer size.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
@MainActor
struct PlaybackOutputTests {
    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    private func interrupt(_ engine: AVAudioEngine) {
        engine.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }

    @Test func explicitResumeAcrossTwoGraphs() async throws {
        let file = try MIDIFile(data: Fixture.song)
        let bank = try Fixture.bank()
        let player = MIDIPlayer()
        player.pausesOnOutputChange = true
        player.volume = 0
        let run = Task { try await player.play(file, soundFont: bank, tail: 0) }
        defer { player.stop(); run.cancel() }
        try await wait { player.currentTime > 0.35 }
        let first = try #require(player.engine)
        let before = player.currentTime
        player.pausesOnOutputChange = false // Applies to the next play request.
        interrupt(first)
        try await wait { player.isWaitingForOutput }
        let position = player.currentTime
        #expect(position >= before)
        #expect(player.state == .paused && player.engine == nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(player.currentTime == position && player.duration == 2)
        player.resume()
        player.pause() // Pause before the replacement graph is even primed.
        try await wait { player.engine?.isRunning == true }
        let second = try #require(player.engine)
        #expect(first !== second)
        interrupt(first) // A stale notification must not pause the new graph.
        try await Task.sleep(for: .milliseconds(80))
        #expect(player.state == .paused && !player.isWaitingForOutput)
        #expect(player.currentTime == position)
        player.resume()
        try await wait { player.currentTime > position + 0.18 }
        player.pause()
        interrupt(second)
        try await wait { player.isWaitingForOutput }
        #expect(player.state == .paused)
        player.resume()
        try await wait { player.state == .finished }
        try await run.value
        #expect(player.currentTime == 2 && !player.isWaitingForOutput)
    }

    @Test func configurationNotificationCanArriveAfterRestart() async throws {
        let file = try MIDIFile(data: Fixture.song)
        let bank = try Fixture.bank()
        let player = MIDIPlayer()
        player.volume = 0
        player.pausesOnOutputChange = true
        let run = Task { try await player.play(file, soundFont: bank, tail: 0) }
        defer { player.stop(); run.cancel() }
        try await wait { player.currentTime > 0.2 }
        let old = try #require(player.engine)
        let before = player.currentTime
        old.stop()
        old.reset()
        old.mainMixerNode.outputVolume = 0
        try old.start()
        try #require(old.isRunning)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: old)
        try await wait { player.isWaitingForOutput }
        #expect(player.state == .paused && player.currentTime >= before)
        #expect(player.engine == nil)
        player.resume()
        try await wait { player.currentTime > before + 0.2 }
        try #require(player.state == .playing)
        #expect(player.engine !== old)
        player.stop()
        try await run.value
    }

    @Test func resetCannotCompleteAnUnplayedTailBeforeTheChangeNotification() async throws {
        // All five buffers, including the dataPlayedBack completion, are
        // already scheduled when play begins. Allow the main actor to run
        // between a restart and the configuration notification.
        let file = try MIDIFile(events: [.init(time: 0, bytes: [0x90, 69, 100])], duration: 0.21)
        let bank = try Fixture.bank()
        let player = MIDIPlayer()
        player.volume = 0
        player.pausesOnOutputChange = true
        let run = Task { try await player.play(file, soundFont: bank, tail: 0) }
        defer { player.stop(); run.cancel() }
        try await wait {
            player.engine?.attachedNodes.contains { ($0 as? AVAudioPlayerNode)?.isPlaying == true } == true
        }
        let old = try #require(player.engine)
        old.stop()
        old.reset()
        old.mainMixerNode.outputVolume = 0
        try old.start()
        try await Task.sleep(for: .milliseconds(20))
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: old)
        try await wait { player.isWaitingForOutput || player.state == .finished }
        try #require(player.isWaitingForOutput)
        #expect(player.currentTime < player.duration)
        player.resume()
        try await wait { player.state == .finished }
        try await run.value
        #expect(player.currentTime == player.duration)
    }

    @Test func stopCancelOrReplaceWhileWaiting() async throws {
        let file = try MIDIFile(data: Fixture.song)
        let bank = try Fixture.bank()
        let player = MIDIPlayer()
        player.volume = 0
        player.pausesOnOutputChange = true
        enum Action: CaseIterable { case stop, cancel, replace }
        for action in Action.allCases {
            let run = Task { try await player.play(file, soundFont: bank) }
            defer { player.stop(); run.cancel() }
            try await wait { player.currentTime > 0 }
            interrupt(try #require(player.engine))
            try await wait { player.isWaitingForOutput }
            switch action {
            case .stop:
                player.stop()
                try await run.value
            case .cancel:
                run.cancel()
                await #expect(throws: CancellationError.self) { try await run.value }
            case .replace:
                let short = try MIDIFile(events: [], duration: 0.09)
                try await player.play(short, soundFont: bank, tail: 0)
                try await run.value
            }
            player.resume()
            #expect(player.state == (action == .replace ? .finished : .stopped))
            #expect(player.engine == nil && !player.isWaitingForOutput)
        }
    }

    @Test func outputLossStillThrowsByDefault() async throws {
        let file = try MIDIFile(data: Fixture.song)
        let bank = try Fixture.bank()
        let player = MIDIPlayer()
        player.volume = 0
        let run = Task { try await player.play(file, soundFont: bank) }
        defer { player.stop(); run.cancel() }
        try await wait { player.currentTime > 0 }
        interrupt(try #require(player.engine))
        do {
            try await run.value
            Issue.record("A lost graph must fail the default play request.")
        } catch NeiroError.output {
            #expect(player.state == .stopped && !player.isWaitingForOutput)
            #expect(player.currentTime == 0)
        }
    }
}
