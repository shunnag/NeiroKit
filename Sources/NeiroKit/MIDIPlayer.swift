// SPDX-License-Identifier: MIT
import AVFAudio
import Combine
import Foundation
import os
import Synchronization

/// Native playback using a bounded queue of already-rendered audio.
/// The audio device never runs the SF2 parser or reads the mapped sample pool.
/// On iOS the app owns audio session policy. Interruption or media service
/// loss stops playback. The app decides when to start a new play request.
@MainActor
public final class MIDIPlayer: ObservableObject {
    public enum State: Equatable, Sendable { case stopped, playing, paused, finished }

    @Published public private(set) var state = State.stopped
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var currentTime: TimeInterval = 0

    /// Read at the start of each play request. When enabled, a lost output
    /// pauses the song and waits for resume() or stop(). Defaults to false.
    public var pausesOnOutputChange = false
    /// True while paused with no audio graph. Observe state for changes.
    public var isWaitingForOutput: Bool { resumeSignal != nil }

    public var volume: Float {
        get { level }
        set {
            level = newValue.isFinite ? min(1, max(0, newValue)) : 0
            output?.withNode { $0.volume = level }
        }
    }

    private var level: Float = 1
    private(set) var engine: AVAudioEngine?
    private var output: PlaybackOutput?
    private var resumeSignal: AsyncStream<Void>.Continuation?
    private var primed = false
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private var generation: UInt64 = 0

    public init() {}

    /// Starts a song, returning when it finishes or is stopped. A new call
    /// replaces the old song, including any buffers still waiting for playback.
    /// A preset is useful for auditions. MIDI program changes still take effect.
    public func play(_ file: MIDIFile, soundFont: SoundFont, preset: SoundFont.Preset? = nil,
                     tail: TimeInterval = 2, polyphony: Int = 256) async throws {
        try await play(file, soundFont: soundFont, preset: preset, tail: tail, polyphony: polyphony,
                       configuration: MIDIConfiguration())
    }

    public func play(_ file: MIDIFile, soundFont: SoundFont, preset: SoundFont.Preset? = nil,
                     tail: TimeInterval = 2, polyphony: Int = 256,
                     configuration: MIDIConfiguration) async throws {
        let renderer = try MIDIRenderer(file: file, soundFont: soundFont, sampleRate: Int(format.sampleRate),
                                        polyphony: polyphony, tail: tail, configuration: configuration)
        if let preset, !renderer.synthesizer.select(bank: preset.bank, program: preset.program,
                                                  channel: configuration.profile == .mt32 ? 1 : 0) {
            throw NeiroError.invalidSoundFont("Preset unavailable.")
        }
        try Task.checkCancellation()
        stop()
        let token = generation
        let preserve = pausesOnOutputChange
        let length = renderer.totalFrames
        let producer = BufferProducer(renderer, preserve: preserve)
        duration = Double(length) / format.sampleRate
        #if os(iOS)
        let sessionObservers = Self.observeSessionStops { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token,
                      self.state == .playing || self.state == .paused else { return }
                self.stop()
            }
        }
        #endif
        defer {
            #if os(iOS)
            for item in sessionObservers { NotificationCenter.default.removeObserver(item) }
            #endif
            if generation == token {
                clearOutput()
                if state != .finished {
                    state = .stopped
                    currentTime = 0
                    duration = 0
                }
            }
        }

        while generation == token {
            try Task.checkCancellation()
            let completed = try await runOutput(producer, length: length, preserve: preserve)
            try Task.checkCancellation()
            guard generation == token else { return }
            if completed {
                state = .finished
                currentTime = duration
                return
            }
            guard preserve else { throw NeiroError.output("The audio output device changed.") }

            // Stay in the caller's task and keep the same synth and limiter.
            // Only an explicit resume may open the replacement output.
            clearOutput()
            let (requests, wake) = AsyncStream<Void>.makeStream()
            resumeSignal = wake
            state = .paused
            var iterator = requests.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }
    }

    private func runOutput(_ producer: BufferProducer, length: Int, preserve: Bool) async throws -> Bool {
        let output = PlaybackOutput()
        let engine = AVAudioEngine()
        output.withNode { node in
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            node.volume = level
        }
        self.engine = engine
        self.output = output
        let unwatch = preserve ? try PlaybackRoute.observe { [weak output] in
            output?.interrupt()
        } : nil
        defer { unwatch?() }
        guard !output.interrupted else { return false }
        do {
            try engine.start()
        } catch {
            if output.interrupted { return false }
            throw error
        }
        // A reconfigured graph may already be running again when the UI
        // receives the notification. Invalidate its callbacks immediately,
        // but never tear down the engine on the notification thread.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak output] _ in
            if preserve {
                output?.invalidate()
            } else {
                Task { @MainActor in
                    guard let output, !output.isRunning else { return }
                    output.invalidate()
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        if state == .stopped { state = .playing }
        try await producer.prime(output)
        try Task.checkCancellation()
        guard self.output === output, output.isRunning else { return false }
        guard length > 0 else { return true }
        primed = true
        var latency: TimeInterval = 0
        output.withNode { node in
            if state == .playing && engine.isRunning { node.play() }
            latency = node.outputPresentationLatency
        }
        // The feeder never waits on the UI. Discard delayed display updates
        // from the previous graph, even when the same song is still playing.
        let (positions, updates) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let clock = Task { @MainActor [weak self] in
            for await end in positions {
                guard let self, self.output === output else { return }
                let time = PlaybackTiming.position(end: end, rate: format.sampleRate, latency: latency)
                if time > currentTime { currentTime = time }
            }
        }
        defer { updates.finish(); clock.cancel() }
        let completed = try await producer.refill(output, updates: updates, latency: latency)
        return completed && output.isRunning
    }

    public func pause() {
        guard state == .playing else { return }
        if primed { output?.withNode { $0.pause() } }
        state = .paused
    }

    public func resume() {
        guard state == .paused else { return }
        if let wake = resumeSignal {
            resumeSignal = nil
            state = .playing
            wake.yield(())
            wake.finish()
            return
        }
        guard engine?.isRunning == true else { return }
        if primed { output?.withNode { $0.play() } }
        state = .playing
    }

    public func stop() {
        generation &+= 1
        clearOutput()
        state = .stopped
        currentTime = 0
        duration = 0
    }

    private func clearOutput() {
        resumeSignal?.finish()
        resumeSignal = nil
        primed = false
        output?.stop()
        engine?.stop()
        output = nil
        engine = nil
    }

    #if os(iOS)
    static func observeSessionStops(center: NotificationCenter = .default,
                                    _ stop: @escaping @Sendable () -> Void) -> [NSObjectProtocol] {
        let session = AVAudioSession.sharedInstance()
        var observers = [AVAudioSession.mediaServicesWereLostNotification,
                         AVAudioSession.mediaServicesWereResetNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in stop() }
        }
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                                object: session, queue: nil) { _ in stop() })
            return observers
        }
        #endif
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: nil) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                stop()
            }
        })
        return observers
    }
    #endif
}

/// File playback keeps a fixed amount of PCM ready at the player node.
/// Bluetooth and AirPlay can still be presenting much older buffers.
enum PlaybackTiming {
    static let frames = 2048
    static let depth = 5

    static func completion(end: Int, total: Int) -> AVAudioPlayerNodeCompletionCallbackType {
        // Refill when rendered, before the route has played the samples.
        // For the last buffer wait for playback so stopping cannot cut off the tail.
        end == total ? .dataPlayedBack : .dataRendered
    }

    // A reset can flush every scheduled callback without rendering it.
    // The player clock restarts at zero on each new graph. Keep one full
    // queue in reserve when its time is missing or stale.
    static func confirmed(end: Int, start: Int, playerTime: AVAudioFramePosition?) -> Int {
        let advance = max(0, min(end - start, Int(playerTime ?? 0)))
        return max(end - depth * frames, start + advance)
    }

    static func position(end: Int, rate: Double, latency: TimeInterval) -> TimeInterval {
        max(0, Double(end) / rate - (latency.isFinite ? max(0, latency) : 0))
    }
}

/// Each graph has its own completion stream. A callback from an old graph
/// can never release a buffer queued on the new one.
private final class PlaybackOutput: Sendable {
    // Some supported SDKs do not declare AVAudioPlayerNode Sendable.
    private let gate = OSAllocatedUnfairLock<AVAudioPlayerNode?>(uncheckedState: AVAudioPlayerNode())
    private let invalid = Atomic(false)
    let completions = AsyncStream<Int>.makeStream()

    var interrupted: Bool { invalid.load(ordering: .acquiring) }
    var isRunning: Bool {
        gate.withLockUnchecked { !interrupted && $0?.engine?.isRunning == true }
    }

    func withNode(_ body: (AVAudioPlayerNode) -> Void) {
        gate.withLockUnchecked { if !interrupted, let node = $0 { body(node) } }
    }

    var playerTime: AVAudioFramePosition? {
        gate.withLockUnchecked {
            guard !interrupted, let node = $0, let stamp = node.lastRenderTime else { return nil }
            return node.playerTime(forNodeTime: stamp)?.sampleTime
        }
    }

    func invalidate() {
        invalid.store(true, ordering: .releasing)
        completions.continuation.finish()
    }

    func interrupt() {
        invalidate()
        // Silence a still-running route even if the UI is busy.
        gate.withLockUnchecked { $0?.volume = 0 }
    }

    func stop() {
        invalidate()
        let node = gate.withLockUnchecked { value in
            defer { value = nil }
            return value
        }
        node?.stop()
    }
}

/// Keep the scheduled queue, at most another queue of unconfirmed callbacks
/// and up to two seconds of rendered audio awaiting presentation.
/// Content is immutable after synthesis. Replaying it must never advance
/// the synth, run MIDI events twice or reapply the limiter.
struct PlaybackHistory<Buffer> {
    private(set) var pending: [(end: Int, buffer: Buffer)] = []
    private var cursor = 0
    private(set) var presentedThrough = 0

    mutating func rewind() { cursor = 0 }

    mutating func replay() -> (end: Int, buffer: Buffer)? {
        guard cursor < pending.count else { return nil }
        defer { cursor += 1 }
        return pending[cursor]
    }

    mutating func append(end: Int, buffer: Buffer) {
        pending.append((end, buffer))
        cursor += 1
    }

    mutating func rendered(end: Int, latency: TimeInterval, rate: Double) {
        let seconds = latency.isFinite ? min(2, max(0, latency)) : 0
        let estimate = end - Int((seconds * rate).rounded(.up))
        presentedThrough = max(presentedThrough, estimate)
        while cursor > 0 && pending[0].end <= presentedThrough {
            pending.removeFirst()
            cursor -= 1
        }
    }
}

extension AVAudioPCMBuffer {
    /// Planar Float32 file playback. Keep the original buffer intact so
    /// another change before playback begins can repeat the same request.
    func playbackSuffix(_ frames: Int) throws -> AVAudioPCMBuffer {
        guard frames < Int(frameLength) else { return self }
        guard frames > 0, !format.isInterleaved, let source = floatChannelData,
              let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = tail.floatChannelData else {
            throw NeiroError.output("Could not allocate playback suffix.")
        }
        let skip = Int(frameLength) - frames
        tail.frameLength = AVAudioFrameCount(frames)
        for i in 0..<Int(format.channelCount) {
            channels[i].update(from: source[i] + skip, count: frames)
        }
        return tail
    }
}

/// Synthesis, conversion and scheduling are serialized here. Neither the UI
/// nor the audio render thread has to fetch or decode SoundFont samples.
private actor BufferProducer {
    private let renderer: MIDIRenderer
    private let format: AVAudioFormat
    private var limiter: StereoLimiter
    private var samples = [Float](repeating: 0, count: PlaybackTiming.frames * 2)
    private var history: PlaybackHistory<AVAudioPCMBuffer>?

    init(_ renderer: sending MIDIRenderer, preserve: Bool) {
        let rate = renderer.synthesizer.sampleRate
        format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        limiter = StereoLimiter(sampleRate: rate)
        self.renderer = renderer
        if preserve { history = PlaybackHistory() }
    }

    func prime(_ output: PlaybackOutput) throws {
        history?.rewind()
        for _ in 0..<PlaybackTiming.depth {
            try scheduleNext(output)
        }
    }

    func refill(_ output: PlaybackOutput, updates: AsyncStream<Int>.Continuation,
                latency: TimeInterval) async throws -> Bool {
        let start = history?.presentedThrough
        for await end in output.completions.stream {
            try Task.checkCancellation()
            guard output.isRunning else { return false }
            let confirmed = start.map {
                PlaybackTiming.confirmed(end: end, start: $0, playerTime: output.playerTime)
            } ?? end
            // A reset can also flush the final dataPlayedBack callback.
            // Keep the tail if the old graph never reached its last frame.
            if end == renderer.totalFrames { return confirmed == end }
            history?.rendered(end: confirmed, latency: latency, rate: format.sampleRate)
            try scheduleNext(output)
            updates.yield(confirmed)
        }
        return false
    }

    private func scheduleNext(_ output: PlaybackOutput) throws {
        try Task.checkCancellation()
        guard output.isRunning else { return }
        let next: (end: Int, buffer: AVAudioPCMBuffer)
        if let saved = history?.replay() {
            // The last confirmed playback position can fall inside a block.
            // Only the first buffer on a new graph can need trimming.
            let remaining = saved.end - (history?.presentedThrough ?? 0)
            next = (saved.end, try saved.buffer.playbackSuffix(remaining))
        } else {
            guard !renderer.isFinished else { return }
            let buffer = try renderNext()
            next = (renderer.position, buffer)
            // The route may disappear while rendering. Save the block
            // before trying to schedule it on that route.
            history?.append(end: next.end, buffer: buffer)
        }
        let end = next.end
        let callback = PlaybackTiming.completion(end: end, total: renderer.totalFrames)
        let signal = output.completions.continuation
        output.withNode { node in
            node.scheduleBuffer(next.buffer, completionCallbackType: callback) { @Sendable _ in
                signal.yield(end)
            }
        }
    }

    private func renderNext() throws -> AVAudioPCMBuffer {
        let frames = min(PlaybackTiming.frames, renderer.totalFrames - renderer.position)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData else {
            throw NeiroError.output("Could not allocate playback buffer.")
        }
        samples.withUnsafeMutableBufferPointer { storage in
            let pcm = UnsafeMutableBufferPointer(rebasing: storage.prefix(frames * 2))
            renderer.render(into: pcm)
            limiter.process(pcm)
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            channel[0][i] = min(1, max(-1, samples[i * 2]))
            channel[1][i] = min(1, max(-1, samples[i * 2 + 1]))
        }
        return buffer
    }
}
