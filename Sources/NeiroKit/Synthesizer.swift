// SPDX-License-Identifier: MIT
import Foundation
internal import NeiroCore

/// A synchronous MIDI 1.0 stream and stereo PCM renderer. Use one serial owner
/// per instance. Ports A and B each have 16 parts and their own byte parser.
public final class Synthesizer {
    public let soundFont: SoundFont
    public let sampleRate: Int
    public private(set) var configuration = MIDIConfiguration()
    private let handle: OpaquePointer

    public init(soundFont: SoundFont, sampleRate: Int = 48_000, polyphony: Int = 256) throws {
        guard let limit = UInt32(exactly: polyphony),
              let synth = neiro_synth_create(soundFont.handle, Double(sampleRate), limit)
        else { throw NeiroError.invalidConfiguration }
        handle = synth
        self.soundFont = soundFont
        self.sampleRate = sampleRate
    }

    public convenience init(soundFont: SoundFont, sampleRate: Int = 48_000, polyphony: Int = 256,
                            configuration: MIDIConfiguration) throws {
        try self.init(soundFont: soundFont, sampleRate: sampleRate, polyphony: polyphony)
        try configure(configuration)
    }

    /// Installs a complete configuration and resets the synth. Invalid settings
    /// leave the previous configuration and sounding voices intact.
    public func configure(_ configuration: MIDIConfiguration) throws {
        try configuration.install(on: handle, soundFont: soundFont)
        self.configuration = configuration
    }

    /// Reports the last committed request. A pending bank change is not a selection.
    public func selection(channel: UInt8 = 0, port: MIDIPort = .a) -> MIDIToneSelection? {
        guard channel < 16 else { return nil }
        var raw = NeiroSelection()
        guard neiro_synth_selection(handle, UInt32(port.rawValue * 16 + channel), &raw) != 0 else { return nil }
        return MIDIToneSelection(raw)
    }

    /// Checks a destination part after channel routing, without sending MIDI.
    /// The result's key selects the SF2 layer. Melodic range extension can
    /// return a different lookup key without changing the played pitch.
    /// Returns nil if no region matches. A match does not imply audible output
    /// because gain, sample data, pedals and available voices also matter.
    public func noteTarget(key: UInt8, velocity: UInt8, channel: UInt8 = 0,
                           port: MIDIPort = .a) -> MIDINoteTarget? {
        guard channel < 16 else { return nil }
        let part = UInt32(port.rawValue * 16 + channel)
        var raw = NeiroNoteTarget()
        guard neiro_synth_note_target(handle, part, UInt32(key), UInt32(velocity), &raw) != 0 else { return nil }
        return MIDINoteTarget(preset: .init(bank: raw.bank, program: raw.preset), key: raw.key, velocity: raw.velocity)
    }

    // Use only on a private analysis synth. Its parser accepts the same
    // running status and split SysEx payloads as the file renderer.
    func scanPresets(_ file: MIDIFile, _ marks: UnsafeMutableBufferPointer<UInt8>) throws {
        let ports = try file.outputPorts()
        guard neiro_synth_scan_presets(handle, 0, nil, 0, marks.baseAddress, marks.count) != 0 else {
            throw NeiroError.invalidConfiguration
        }
        for event in file.events {
            guard let port = ports[event.port] else { throw NeiroError.invalidMIDI("Unknown MIDI port.") }
            let ok = event.bytes.withUnsafeBufferPointer {
                neiro_synth_scan_presets(handle, UInt32(port.rawValue), $0.baseAddress, $0.count,
                                         marks.baseAddress, marks.count)
            }
            if ok == 0 { throw NeiroError.invalidConfiguration }
        }
    }

    deinit { neiro_synth_free(handle) }

    public var activeVoices: Int { neiro_synth_active_voices(handle) }

    /// Linear output gain from 0 to 16. The initial value is 0.5.
    public func setGain(_ gain: Float) { neiro_synth_set_gain(handle, gain) }

    /// Resets controllers, presets, pedals, parser, voices and effects. Preserves output gain.
    public func reset() { neiro_synth_reset(handle) }

    public enum SnapshotError: Error, LocalizedError, Sendable {
        case saveFailed, restoreFailed
        public var errorDescription: String? {
            switch self {
            case .saveFailed: "Could not save the synthesizer state."
            case .restoreFailed: "Could not restore the synthesizer state. Check the data and format version."
            }
        }
    }

    /// Captures the MIDI parsers and musical settings, excluding samples,
    /// sounding voices, effect history and host configuration. May allocate.
    public func snapshot() throws -> Data {
        let size = neiro_synth_snapshot_size(handle)
        guard size > 0 else { throw SnapshotError.saveFailed }
        var data = Data(count: size)
        let written = data.withUnsafeMutableBytes {
            neiro_synth_snapshot(handle, $0.baseAddress, $0.count)
        }
        guard written == size else { throw SnapshotError.saveFailed }
        return data
    }

    /// Restores MIDI state using this synth's current bank, mappings and rate.
    /// Success silences existing voices and tails. Failure changes nothing.
    /// Call on your serial control path, outside the audio device callback.
    public func restore(_ data: Data) throws {
        let ok = data.withUnsafeBytes { neiro_synth_restore(handle, $0.baseAddress, $0.count) }
        guard ok != 0 else { throw SnapshotError.restoreFailed }
    }

    /// Releases every note, including pedal-held notes, allowing release tails to play.
    public func releaseNotes() { neiro_synth_release_notes(handle) }

    /// Advances active notes silently. Effect tails and filter history are
    /// discarded. Surviving voices fade in over the next two milliseconds.
    public func advance(frames: Int) {
        precondition(frames >= 0)
        neiro_synth_advance(handle, frames)
    }

    /// Selects an exact preset on a zero-based channel. Returns false without changing
    /// the current selection if the channel or requested preset is unavailable.
    @discardableResult
    public func select(bank: UInt16, program: UInt16, channel: UInt8 = 0) -> Bool {
        select(bank: bank, program: program, channel: channel, port: .a)
    }

    @discardableResult
    public func select(bank: UInt16, program: UInt16, channel: UInt8 = 0, port: MIDIPort) -> Bool {
        guard channel < 16 else { return false }
        return neiro_synth_select(handle, UInt32(port.rawValue * 16 + channel), UInt32(bank), UInt32(program)) != 0
    }

    /// Apply one host-generated MIDI 1.0 channel message immediately.
    /// Preserves running status, partial messages and SysEx on both ports.
    /// Use a status in 0x80...0xEF, with the channel in the low four bits.
    /// Data bytes must be in 0...127. Omit data2 or use zero for program
    /// change and channel pressure. Returns false on invalid input.
    ///
    /// This does not refresh Active Sensing. Use send(_:port:) for the
    /// monitored byte stream. Serialize all calls on this synthesizer.
    @discardableResult
    public func sendChannelMessage(_ status: UInt8, _ data1: UInt8, _ data2: UInt8 = 0,
                                   port: MIDIPort = .a) -> Bool {
        neiro_synth_send_channel(handle, UInt32(port.rawValue), status, data1, data2) != 0
    }

    public func send(_ byte: UInt8) { neiro_synth_write(handle, byte) }

    public func send(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { neiro_synth_send(handle, $0.baseAddress, $0.count) }
    }

    public func send(_ byte: UInt8, port: MIDIPort) {
        neiro_synth_write_port(handle, UInt32(port.rawValue), byte)
    }

    public func send(_ bytes: [UInt8], port: MIDIPort) {
        bytes.withUnsafeBufferPointer { send($0, port: port) }
    }

    /// Consumes the bytes synchronously, without retaining their storage.
    public func send(_ bytes: UnsafeBufferPointer<UInt8>, port: MIDIPort = .a) {
        neiro_synth_send_port(handle, UInt32(port.rawValue), bytes.baseAddress, bytes.count)
    }

    /// Replaces pairs of interleaved left/right samples. Floating-point samples
    /// retain mix headroom and may exceed ±1. Use a limiter when appropriate.
    public func render(into samples: UnsafeMutableBufferPointer<Float>) {
        precondition(samples.count.isMultiple(of: 2), "Stereo rendering needs complete frames")
        neiro_synth_render(handle, samples.baseAddress, samples.count / 2)
    }

    /// Replaces two non-overlapping Float32 channels with one sample per frame.
    public func render(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>) {
        precondition(left.count == right.count, "Stereo channels need equal lengths")
        neiro_synth_render_planar(handle, left.baseAddress, right.baseAddress, left.count)
    }

    public func render(frames: Int) -> [Float] {
        precondition(frames >= 0 && frames <= Int.max / 2)
        var result = [Float](repeating: 0, count: frames * 2)
        result.withUnsafeMutableBufferPointer { render(into: $0) }
        return result
    }

    /// Adds to an initialized interleaved Float32 mix without clipping.
    public func mix(into samples: UnsafeMutableBufferPointer<Float>) {
        precondition(samples.count.isMultiple(of: 2), "Stereo mixing needs complete frames")
        neiro_synth_mix_f32(handle, samples.baseAddress, samples.count / 2)
    }

    /// Adds to two initialized, non-overlapping Float32 channels without clipping.
    public func mix(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>) {
        precondition(left.count == right.count, "Stereo channels need equal lengths")
        neiro_synth_mix_planar(handle, left.baseAddress, right.baseAddress, left.count)
    }

    /// Adds into a host mixer using signed 32-bit stereo and a 16-bit signal scale.
    public func mix(into samples: UnsafeMutableBufferPointer<Int32>) {
        precondition(samples.count.isMultiple(of: 2), "Stereo mixing needs complete frames")
        neiro_synth_mix_i32(handle, samples.baseAddress, samples.count / 2)
    }
}
