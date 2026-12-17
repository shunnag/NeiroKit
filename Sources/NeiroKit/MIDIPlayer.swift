// SPDX-License-Identifier: MIT
import AVFAudio
import Combine
import Foundation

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
            node?.volume = level
        }
    }

    private var level: Float = 1
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private var generation: UInt64 = 0
    private var signal: AsyncStream<Int>.Continuation?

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
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        node.volume = level
        self.engine = engine
        self.node = node
        duration = Double(renderer.totalFrames) / format.sampleRate
        let producer = BufferProducer(renderer)
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        signal = continuation
        // Hardware reconfiguration can stop AVAudioEngine before a pending
        // buffer completion fires. Wake the consumer instead of waiting forever.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token, self.engine?.isRunning != true else { return }
                continuation.finish()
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
            continuation.finish()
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
        var completion = stream.makeAsyncIterator()
        var queued = 0, played = 0
        var exhausted = false, started = false
        while generation == token {
            try Task.checkCancellation()
            while queued < 5 && !exhausted {
                let samples = await producer.next()
                try Task.checkCancellation()
                guard generation == token else { return }
                guard !samples.isEmpty else { exhausted = true; break }
                let frames = samples.count / 2
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                      let channel = buffer.floatChannelData else {
                    throw NeiroError.output("Could not allocate playback buffer.")
                }
                buffer.frameLength = AVAudioFrameCount(frames)
                for i in 0..<frames {
                    channel[0][i] = min(1, max(-1, samples[i * 2]))
                    channel[1][i] = min(1, max(-1, samples[i * 2 + 1]))
                }
                node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable _ in
                    continuation.yield(frames)
                }
                queued += 1
            }
            if queued == 0 {
                state = .finished
                currentTime = duration
                return
            }
            guard engine.isRunning else { throw NeiroError.output("The audio output device changed.") }
            if !started && state == .playing { node.play(); started = true }
            let completed = await completion.next()
            try Task.checkCancellation()
            guard generation == token else { return }
            guard let count = completed, engine.isRunning else {
                throw NeiroError.output("The audio output device changed.")
            }
            played += count
            currentTime = Double(played) / format.sampleRate
            queued -= 1
        }
    }

    public func pause() {
        guard state == .playing else { return }
        node?.pause()
        state = .paused
    }

    public func resume() {
        guard state == .paused, engine?.isRunning == true else { return }
        node?.play()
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
        signal?.finish()
        signal = nil
        node?.stop()
        engine?.stop()
        node = nil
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

/// This actor owns the complete synthesizer and advances it on the cooperative
/// pool, independently of UI redraws and the system audio callback.
private actor BufferProducer {
    let renderer: MIDIRenderer

    private var limiter: StereoLimiter

    init(_ renderer: sending MIDIRenderer) {
        limiter = StereoLimiter(sampleRate: renderer.synthesizer.sampleRate)
        self.renderer = renderer
    }

    func next() -> [Float] {
        let count = min(2048, renderer.totalFrames - renderer.position)
        var samples = [Float](repeating: 0, count: count * 2)
        samples.withUnsafeMutableBufferPointer {
            renderer.render(into: $0)
            limiter.process($0)
        }
        return samples
    }
}
