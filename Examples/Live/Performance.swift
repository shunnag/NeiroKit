// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Foundation
import NeiroKit
import SwiftUI

// The keyboard prepares a single preset on a loading thread. The host
// library keeps its own default for arbitrary multi-preset selections.
enum KeyboardPatch {
    static let byteLimit = 128 * 1024 * 1024

    static func prepare(_ font: SoundFont, _ address: SoundFontAddress,
                        maximumSampleBytes: Int = byteLimit) throws -> SoundFont {
        let bytes = try font.requiredSampleBytes(for: [address])
        guard bytes <= maximumSampleBytes else {
            let needed = (bytes - 1) / (1024 * 1024) + 1
            let limit = maximumSampleBytes / (1024 * 1024)
            throw NeiroError.invalidSoundFont(
                "この音色には約 \(needed) MiB が必要です。鍵盤の上限は \(limit) MiB です。別の音色を選んでください。")
        }
        return try font.preparing([address], maximumSampleBytes: maximumSampleBytes)
    }
}

// On-screen notes always use the same velocity. Check their SF2 layers
// once when preparing a patch, outside the MIDI and audio callbacks.
struct ScreenSamples: Sendable {
    static let velocity: UInt8 = 106
    static let bases = 12...96
    private let notes: IndexSet

    init(_ notes: IndexSet = []) { self.notes = notes }

    init(font: SoundFont, preset: SoundFontAddress) {
        var available = IndexSet()
        for key in 0...127 where font.hasRegion(at: preset, key: UInt8(key), velocity: Self.velocity) {
            available.insert(key)
        }
        notes = available
    }

    func contains(_ note: Int) -> Bool { notes.contains(note) }

    func count(base: Int, width: Int) -> Int {
        notes.count(in: base..<(base + width))
    }

    // Prefer more mapped keys, then the nearest octave. Leave the choice
    // to the player. MIDI input and the original SF2 map never change.
    func suggestion(from base: Int, width: Int) -> Int? {
        guard count(base: base, width: width) == 0 else { return nil }
        var best: Int?, most = 0, distance = Int.max
        for candidate in stride(from: Self.bases.lowerBound, through: Self.bases.upperBound, by: 12) {
            let hits = count(base: candidate, width: width)
            guard hits > 0 else { continue }
            let shift = abs(candidate - base)
            if hits > most || (hits == most && shift < distance) {
                best = candidate
                most = hits
                distance = shift
            }
        }
        return best
    }
}

// Keep the process's Core MIDI client alive when the last keyboard closes.
// Releasing the last client can stop the server and prevent reopening.
@MainActor
private final class KeyboardMIDI {
    static let shared = KeyboardMIDI()
    private var client = MIDIClientRef()
    private let listeners = NSHashTable<Performance>.weakObjects()

    func attach(_ session: Performance) throws -> MIDIClientRef {
        if client == 0 {
            var newClient = MIDIClientRef()
            let status = MIDIClientCreateWithBlock("NeiroKit Live" as CFString, &newClient) { @Sendable [weak self] _ in
                Task { @MainActor in
                    for listener in self?.listeners.allObjects ?? [] { listener.refresh() }
                }
            }
            guard status == noErr else { throw NeiroError.invalidMIDI("Core MIDI \(status)") }
            client = newClient
        }
        listeners.add(session)
        return client
    }

    func detach(_ session: Performance) {
        listeners.remove(session)
    }
}

/// Application policy for one live instrument. Neither a Swift task nor the
/// UI is involved when a hardware key reaches the real-time input port.
@MainActor
final class Performance: ObservableObject {
    struct Input: Identifiable, Equatable {
        let id: MIDIEndpointRef
        let name: String
    }

    @Published private(set) var inputs: [Input] = []
    @Published private(set) var inputID = MIDIEndpointRef()
    @Published private(set) var live: LiveInstrument?
    private(set) var samples = ScreenSamples()
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    @Published var volume: Float = 0.5 {
        didSet { engine?.mainMixerNode.outputVolume = volume }
    }
    private var engine: AVAudioEngine?
    private(set) var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var attached = MIDIEndpointRef()
    private var buffer = OutputBuffer()
    private var observers = [NSObjectProtocol]()
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    func open() {
        guard client == 0 else { return }
        do {
            client = try KeyboardMIDI.shared.attach(self)
            refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    func refresh() {
        guard client != 0 else { return }
        let available: [Input] = (0..<MIDIGetNumberOfSources()).compactMap { index in
            let source = MIDIGetSource(index)
            guard source != 0 else { return nil }
            var label: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &label)
            let name = label?.takeRetainedValue() as String? ?? "MIDI \(index + 1)"
            return Input(id: source, name: name)
        }
        if inputs != available { inputs = available }
        if inputID != 0 && !available.contains(where: { $0.id == inputID }) {
            selectInput(0)
            message = "MIDI 入力の接続が切れました。"
        }
    }

    func selectInput(_ source: MIDIEndpointRef) {
        disconnect()
        live?.panic()
        inputID = source
        if let live {
            do { try connect(live) }
            catch {
                inputID = 0
                message = error.localizedDescription
            }
        }
    }

    private func connect(_ instrument: LiveInstrument) throws {
        guard inputID != 0 else { return }
        let port = try instrument.makeMIDIInputPort(client: client)
        let result = MIDIPortConnectSource(port, inputID, nil)
        guard result == noErr else {
            MIDIPortDispose(port)
            throw NeiroError.invalidMIDI("入力機器に接続できませんでした（\(result)）。")
        }
        inputPort = port
        attached = inputID
    }

    private func disconnect() {
        if inputPort != 0 {
            MIDIPortDisconnectSource(inputPort, attached)
            MIDIPortDispose(inputPort)
            inputPort = 0
            attached = 0
        }
    }

    func start(font: SoundFont, preset: SoundFont.Preset, frames: UInt32, trim: Bool) {
        message = nil
        stop()
        guard message == nil else { return }
        loading = true
        let token = generation
        task = Task {
            do {
                let address = SoundFontAddress(bank: preset.bank, program: preset.program)
                let (prepared, samples) = try await Task.detached(priority: .userInitiated) {
                    let bank = try KeyboardPatch.prepare(font, address)
                    return (bank, ScreenSamples(font: bank, preset: address))
                }.value
                try Task.checkCancellation()
                try buffer.request(frames)
                let graph = AVAudioEngine()
                let output = graph.outputNode.outputFormat(forBus: 0)
                guard output.channelCount > 0, output.sampleRate > 0 else {
                    throw NeiroError.output("音声出力を利用できません。")
                }
                let rate = output.sampleRate
                let instrument = try await Task.detached(priority: .userInitiated) {
                    try LiveInstrument(prepared: prepared, sampleRate: rate,
                                       fixedPreset: address, trimDefaultDelay: trim)
                }.value
                try Task.checkCancellation()
                // Allow a key arriving during a long output request to
                // join the part of the buffer that is still unwritten.
                instrument.refreshesInputDuringRender = true
                let node = instrument.makeSourceNode(limiting: true)
                graph.attach(node)
                #if compiler(>=6.4)
                if #available(macOS 27.0, iOS 27.0, *) {
                    try graph.connectNode(node, to: graph.mainMixerNode, format: instrument.audioFormat)
                } else {
                    graph.connect(node, to: graph.mainMixerNode, format: instrument.audioFormat)
                }
                #else
                graph.connect(node, to: graph.mainMixerNode, format: instrument.audioFormat)
                #endif
                graph.mainMixerNode.outputVolume = volume
                engine = graph
                graph.prepare()
                try graph.start()
                observe(graph, token: token)
                // A device change during startup may have stopped the
                // graph before the observer was installed.
                guard graph.isRunning else {
                    throw NeiroError.output("音声出力が変わりました。演奏を再開してください。")
                }
                self.samples = samples
                live = instrument
                loading = false
                try connect(instrument)
            } catch {
                guard generation == token else { return }
                message = error.localizedDescription
                stop()
            }
        }
    }

    private func observe(_ graph: AVAudioEngine, token: UInt64) {
        let center = NotificationCenter.default
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.message = "音声出力が変わりました。演奏を再開してください。"
                self.stop()
            }
        }
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: graph,
                                            queue: nil) { _ in changed() })
        #if os(iOS)
        for name in [AVAudioSession.mediaServicesWereLostNotification,
                     AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in changed() })
        }
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                                object: nil, queue: nil) { _ in changed() })
            return
        }
        #endif
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: nil) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                changed()
            }
        })
        #endif
    }

    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
        loading = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        disconnect()
        engine?.stop()
        engine = nil
        live = nil
        do { try buffer.restore() }
        catch { message = "バッファ設定の復元に失敗しました。\(error.localizedDescription)" }
    }

    func close() {
        stop()
        KeyboardMIDI.shared.detach(self)
        client = 0
        inputs = []
        inputID = 0
    }
}
