// SPDX-License-Identifier: MIT
internal import NeiroCore

/// A synchronous MIDI 1.0 stream and stereo PCM renderer. Use one serial owner
/// per instance. Create separate instances for independent MIDI ports.
public final class Synthesizer {
    public let soundFont: SoundFont
    public let sampleRate: Int
    private let handle: OpaquePointer

    public init(soundFont: SoundFont, sampleRate: Int = 48_000, polyphony: Int = 256) throws {
        guard let limit = UInt32(exactly: polyphony),
              let synth = neiro_synth_create(soundFont.handle, Double(sampleRate), limit)
        else { throw NeiroError.invalidConfiguration }
        handle = synth
        self.soundFont = soundFont
        self.sampleRate = sampleRate
    }

    deinit { neiro_synth_free(handle) }

    public var activeVoices: Int { neiro_synth_active_voices(handle) }

    /// Linear output gain from 0 to 16. The initial value is 0.5.
    public func setGain(_ gain: Float) { neiro_synth_set_gain(handle, gain) }

    /// Resets controllers, presets, pedals, parser, voices and effects. Preserves output gain.
    public func reset() { neiro_synth_reset(handle) }

    /// Releases every note, including pedal-held notes, allowing release tails to play.
    public func releaseNotes() { neiro_synth_release_notes(handle) }

    /// Selects an exact preset on a zero-based channel. Returns false without changing
    /// the current selection if the channel or requested preset is unavailable.
    @discardableResult
    public func select(bank: UInt16, program: UInt16, channel: UInt8 = 0) -> Bool {
        neiro_synth_select(handle, UInt32(channel), UInt32(bank), UInt32(program)) != 0
    }

    public func send(_ byte: UInt8) { neiro_synth_write(handle, byte) }

    public func send(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { neiro_synth_send(handle, $0.baseAddress, $0.count) }
    }

    /// Replaces pairs of interleaved left/right samples. Floating-point samples
    /// retain mix headroom and may exceed ±1. Use a limiter when appropriate.
    public func render(into samples: UnsafeMutableBufferPointer<Float>) {
        precondition(samples.count.isMultiple(of: 2), "Stereo rendering needs complete frames")
        neiro_synth_render(handle, samples.baseAddress, samples.count / 2)
    }

    public func render(frames: Int) -> [Float] {
        precondition(frames >= 0 && frames <= Int.max / 2)
        var result = [Float](repeating: 0, count: frames * 2)
        result.withUnsafeMutableBufferPointer { render(into: $0) }
        return result
    }

    /// Adds into a host mixer using signed 32-bit stereo and a 16-bit signal scale.
    public func mix(into samples: UnsafeMutableBufferPointer<Int32>) {
        precondition(samples.count.isMultiple(of: 2), "Stereo mixing needs complete frames")
        neiro_synth_mix_i32(handle, samples.baseAddress, samples.count / 2)
    }
}
