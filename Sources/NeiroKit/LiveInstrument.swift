// SPDX-License-Identifier: MIT
import Foundation
internal import NeiroCore

/// A live MIDI instrument with concurrent inputs and one audio output.
/// Prepare it on a loading thread. Drive it from a single source node or
/// a single render loop. Calls to send and panic may overlap rendering.
public final class LiveInstrument: @unchecked Sendable {
    public let sampleRate: Double
    public let polyphony: Int
    public let preparedSampleBytes: Int
    let handle: OpaquePointer

    /// Load one preset for all 32 input channels. Bank Select and Program
    /// Change cannot switch away from the selected instrument during a take.
    /// Set trimDefaultDelay to omit the SF2 default 1/1024 s of silence on
    /// key-down. This preserves attacks and offsets between layers.
    public convenience init(soundFont: SoundFont, preset: SoundFontAddress,
                            sampleRate: Double, polyphony: Int = 64, gain: Float = 0.5,
                            trimDefaultDelay: Bool = false,
                            maximumSampleBytes: Int = 64 * 1024 * 1024) throws {
        let ready = try soundFont.preparing([preset], maximumSampleBytes: maximumSampleBytes)
        try self.init(prepared: ready, sampleRate: sampleRate, polyphony: polyphony,
                      gain: gain, fixedPreset: preset, trimDefaultDelay: trimDefaultDelay)
    }

    /// Share decoded samples among instruments. When fixedPreset is nil,
    /// use the configured MIDI profile, mappings and channel program changes.
    public init(prepared: SoundFont, sampleRate: Double, polyphony: Int = 64,
                gain: Float = 0.5, fixedPreset: SoundFontAddress? = nil,
                trimDefaultDelay: Bool = false,
                configuration: MIDIConfiguration = .init()) throws {
        guard prepared.preparedSampleBytes > 0 else {
            throw NeiroError.invalidSoundFont("Call preparing(_:maximumSampleBytes:) before live playback.")
        }
        guard let limit = UInt32(exactly: polyphony),
              let synth = neiro_synth_create(prepared.handle, sampleRate, limit)
        else { throw NeiroError.invalidConfiguration }
        do {
            try configuration.install(on: synth, soundFont: prepared)
            neiro_synth_set_gain(synth, gain)
            var info = NeiroErrorInfo()
            let result: OpaquePointer?
            let flags = trimDefaultDelay ? NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue : 0
            if let fixedPreset {
                var address = NeiroPresetAddress(bank: fixedPreset.bank, program: fixedPreset.program)
                result = neiro_live_create_ex(synth, &address, flags, &info)
            } else {
                result = neiro_live_create_ex(synth, nil, flags, &info)
            }
            guard let result else { throw NeiroError.invalidMapping(SoundFont.message(info)) }
            handle = result
        } catch {
            neiro_synth_free(synth)
            throw error
        }
        self.sampleRate = sampleRate
        self.polyphony = polyphony
        preparedSampleBytes = prepared.preparedSampleBytes
    }

    deinit { neiro_live_free(handle) }

    /// When enabled, also check for arriving MIDI between synthesis blocks
    /// during output requests longer than 64 frames. A late event can affect
    /// the unrendered tail. No previously rendered frame is changed.
    /// Defaults to false. The option is sampled once per render call.
    public var refreshesInputDuringRender: Bool {
        get { neiro_live_input_refresh(handle) != 0 }
        set { neiro_live_set_input_refresh(handle, newValue ? 1 : 0) }
    }

    /// Submit a MIDI 1.0 channel voice event, Active Sensing (FE), or
    /// transport traffic (F8, FA, FB, FC). Use zero data bytes for the
    /// latter messages. Only FE starts link monitoring. Transport events
    /// refresh the link without starting a sequencer. Host ticks are in
    /// the Core MIDI / mach_absolute_time clock. Zero means as soon as possible.
    /// Returns false for invalid messages or an input overrun.
    @discardableResult
    public func send(_ status: UInt8, _ data1: UInt8, _ data2: UInt8 = 0,
                     port: MIDIPort = .a, at hostTime: UInt64 = 0) -> Bool {
        neiro_live_send(handle, UInt32(port.rawValue), status, data1, data2, hostTime) != 0
    }

    /// Queue one or more complete MIDI 1.0 channel voice messages at the
    /// same host time. Include each status byte, even for repeated notes.
    /// The input is borrowed for this call. The renderer cannot see a
    /// partial batch. Valid batches contain 1...1,024 messages on one port.
    /// Malformed input changes nothing. If a valid batch will not fit,
    /// it is rejected and triggers the same panic as a single lost message.
    @discardableResult
    public func sendChannelMessages(_ bytes: UnsafeBufferPointer<UInt8>, port: MIDIPort = .a,
                                    at hostTime: UInt64 = 0) -> Bool {
        neiro_live_send_channels(handle, UInt32(port.rawValue), bytes.baseAddress, bytes.count, hostTime) != 0
    }

    /// Array convenience for app controls outside realtime callbacks.
    @discardableResult
    public func sendChannelMessages(_ bytes: [UInt8], port: MIDIPort = .a, at hostTime: UInt64 = 0) -> Bool {
        bytes.withUnsafeBufferPointer { sendChannelMessages($0, port: port, at: hostTime) }
    }

    /// Submit one F0 ... F7 message, including its framing. Payloads of
    /// 1...2048 seven-bit bytes are copied before this call returns.
    /// Fixed-preset instruments reject SysEx. True indicates admission,
    /// even for a device address or parameter the synth will ignore.
    @discardableResult
    public func sendSystemExclusive(_ bytes: UnsafeBufferPointer<UInt8>,
                                    port: MIDIPort = .a, at hostTime: UInt64 = 0) -> Bool {
        neiro_live_send_sysex(handle, UInt32(port.rawValue), bytes.baseAddress, bytes.count, hostTime) != 0
    }

    /// Array convenience for use outside realtime callbacks.
    @discardableResult
    public func sendSystemExclusive(_ bytes: [UInt8], port: MIDIPort = .a,
                                    at hostTime: UInt64 = 0) -> Bool {
        bytes.withUnsafeBufferPointer { sendSystemExclusive($0, port: port, at: hostTime) }
    }

    /// Cancel pending events, voices and effects at the next input check.
    public func panic() { neiro_live_panic(handle) }

    /// Queue overruns automatically trigger panic to prevent stuck notes.
    public var overruns: UInt64 { neiro_live_overruns(handle) }

    /// Last completed host request, or zero before the first render. For a
    /// device estimate use this together with the route's presentation latency.
    public var lastRenderFrameCount: Int { neiro_live_last_frames(handle) }

    /// Single output consumer. Pass the host time of frame 0 or zero for
    /// immediate, untimed playback. Output can exceed ±1 before final mixing.
    public func render(into stereo: UnsafeMutableBufferPointer<Float>, at hostTime: UInt64 = 0) {
        precondition(stereo.count.isMultiple(of: 2))
        neiro_live_render(handle, stereo.baseAddress, stereo.count / 2, hostTime)
    }

    /// Same timeline with separate, equally sized Float32 channels.
    public func render(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>,
                       at hostTime: UInt64 = 0) {
        precondition(left.count == right.count)
        neiro_live_render_planar(handle, left.baseAddress, right.baseAddress, left.count, hostTime)
    }
}
