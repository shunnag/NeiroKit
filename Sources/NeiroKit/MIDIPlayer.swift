// SPDX-License-Identifier: MIT
import AVFAudio
import Combine
import Foundation
import os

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
    public var volume: Float {
        get { level }
        set {
            level = newValue.isFinite ? min(1, max(0, newValue)) : 0
            producer?.withNode { $0.volume = level }
        }
    }

    private var level: Float = 1
    private var engine: AVAudioEngine?
    private var producer: BufferProducer?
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
        // Create the graph only for playback. Never reuse audio objects from
        // before a media services reset or set the host's session category.
        let engine = AVAudioEngine()
        let length = renderer.totalFrames
        let producer = BufferProducer(renderer)
        producer.withNode { node in
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            node.volume = level
        }
        self.engine = engine
        self.producer = producer
        duration = Double(length) / format.sampleRate
        // Hardware reconfiguration can stop AVAudioEngine before a pending
        // buffer completion fires. Wake the consumer instead of waiting forever.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token, self.engine?.isRunning != true else { return }
                producer.stop()
            }
        }
        #if os(iOS)
        let sessionObservers = Self.observeSessionStops { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token, self.engine != nil else { return }
                self.stop()
            }
        }
        #endif
        defer {
            NotificationCenter.default.removeObserver(observer)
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
        try engine.start()
        state = .playing
        try await producer.prime()
        try Task.checkCancellation()
        guard generation == token else { return }
        guard engine.isRunning else { throw NeiroError.output("The audio output device changed.") }
        if length > 0 {
            primed = true
            var latency: TimeInterval = 0
            producer.withNode { node in
                if state == .playing { node.play() }
                latency = node.outputPresentationLatency
            }
            // Only the latest display position matters. A busy main thread
            // must never hold up the next buffer or accumulate UI work.
            let (positions, updates) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let clock = Task { @MainActor [weak self] in
                for await end in positions {
                    guard let self, generation == token, state == .playing || state == .paused else { return }
                    let time = PlaybackTiming.position(end: end, rate: format.sampleRate, latency: latency)
                    if time > currentTime { currentTime = time }
                }
            }
            defer { updates.finish(); clock.cancel() }
            let completed = try await producer.refill(updates)
            try Task.checkCancellation()
            guard generation == token else { return }
            guard completed, engine.isRunning else { throw NeiroError.output("The audio output device changed.") }
        }
        state = .finished
        currentTime = duration
    }

    public func pause() {
        guard state == .playing else { return }
        if primed { producer?.withNode { $0.pause() } }
        state = .paused
    }

    public func resume() {
        guard state == .paused, engine?.isRunning == true else { return }
        if primed { producer?.withNode { $0.play() } }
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
        primed = false
        producer?.stop()
        engine?.stop()
        producer = nil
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

    static func position(end: Int, rate: Double, latency: TimeInterval) -> TimeInterval {
        max(0, Double(end) / rate - (latency.isFinite ? max(0, latency) : 0))
    }
}

/// Synthesis, conversion and scheduling are serialized here. Neither the UI
/// nor the audio render thread has to fetch or decode SoundFont samples.
private actor BufferProducer {
    // Some supported SDKs do not declare AVAudioPlayerNode Sendable.
    // Keep it inside one gate shared by transport controls and the feeder.
    private nonisolated let output = OSAllocatedUnfairLock<AVAudioPlayerNode?>(
        uncheckedState: AVAudioPlayerNode()
    )
    private nonisolated let completions = AsyncStream<Int>.makeStream()
    private let renderer: MIDIRenderer
    private let format: AVAudioFormat
    private var limiter: StereoLimiter
    private var samples = [Float](repeating: 0, count: PlaybackTiming.frames * 2)

    init(_ renderer: sending MIDIRenderer) {
        let rate = renderer.synthesizer.sampleRate
        format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        limiter = StereoLimiter(sampleRate: rate)
        self.renderer = renderer
    }

    nonisolated func withNode(_ body: (AVAudioPlayerNode) -> Void) {
        output.withLockUnchecked { if let node = $0 { body(node) } }
    }

    nonisolated func stop() {
        // Revoke access before stopping. A render already in progress can
        // finish its CPU work but cannot submit another buffer to this node.
        let node = output.withLockUnchecked { value in
            defer { value = nil }
            return value
        }
        completions.continuation.finish()
        node?.stop()
    }

    func prime() throws {
        for _ in 0..<PlaybackTiming.depth {
            guard !renderer.isFinished else { break }
            try scheduleNext()
        }
    }

    func refill(_ updates: AsyncStream<Int>.Continuation) async throws -> Bool {
        for await end in completions.stream {
            try Task.checkCancellation()
            if end == renderer.totalFrames { return true }
            if !renderer.isFinished { try scheduleNext() }
            updates.yield(end)
        }
        return false
    }

    private func scheduleNext() throws {
        try Task.checkCancellation()
        guard output.withLock({ $0 != nil }) else { return }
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
        let end = renderer.position
        let callback = PlaybackTiming.completion(end: end, total: renderer.totalFrames)
        let signal = completions.continuation
        // Neither the sample renderer nor the completion handler enters the gate.
        withNode { node in
            node.scheduleBuffer(buffer, completionCallbackType: callback) { @Sendable _ in
                signal.yield(end)
            }
        }
    }
}
