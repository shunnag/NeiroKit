// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Foundation
internal import NeiroAudio

public extension LiveInstrument {
    /// Match the connection to the rendering rate to avoid a resampler.
    /// A node's output format is only established when it is connected.
    var audioFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    }

    /// Connect with this instrument's audioFormat. Use one node per instrument.
    /// The engine requests its next block directly, with no player-node queue.
    /// Session category, hardware buffer size and final mix gain belong to the host.
    /// Set limiting for direct speaker output to bound peaks without lookahead.
    func makeSourceNode(limiting: Bool = false) -> AVAudioSourceNode {
        neiro_audio_source(handle, sampleRate, limiting)
    }

    /// Create a Core MIDI 1.0 input port on the host's client. Connect the
    /// selected source with MIDIPortConnectSource and dispose the port when
    /// finished. A nil group accepts all UMP groups on the indicated port.
    func makeMIDIInputPort(client: MIDIClientRef, name: String = "NeiroKit",
                           port: MIDIPort = .a, group: UInt8? = nil) throws -> MIDIPortRef {
        if let group, group >= 16 { throw NeiroError.invalidMIDI("Expected group 0...15.") }
        var result = MIDIPortRef()
        let status = neiro_midi_input(handle, UInt32(port.rawValue), group.map(Int32.init) ?? -1,
                                      client, name as CFString, &result)
        guard status == noErr else {
            throw NeiroError.invalidMIDI("Core MIDI input failed (\(status)).")
        }
        return result
    }

    /// Forward an existing MIDI 1.0 event list, preserving packet timestamps.
    /// Counts accepted channel voice messages, Active Sensing and SysEx7
    /// packets. Transport clocks can renew a monitored port. A fragmented
    /// SysEx can account for several packets. The
    /// list is borrowed. A fixed-preset instrument ignores SysEx.
    ///
    /// Supported channel voice messages in a single channel-only packet
    /// (up to 1,024 messages) reach the renderer together if they fit in
    /// the input queue. Separate packets can reach different callbacks.
    @discardableResult
    func receive(_ events: UnsafePointer<MIDIEventList>, port: MIDIPort = .a, group: UInt8? = nil) -> Int {
        Int(neiro_midi_receive(handle, UInt32(port.rawValue), group.map(Int32.init) ?? -1, events))
    }

    /// Forward an existing Core MIDI event list in either protocol.
    /// MIDI 1.0 lists use the same path as receive(_:port:group:). For MIDI
    /// 2.0, translate supported channel voice messages to MIDI 1.0 precision.
    /// A banked Program Change or absolute RPN/NRPN counts as one input.
    /// Note attributes, per-note controllers and bend, relative controls and SysEx8
    /// are not translated. The list is borrowed only during this call.
    /// The same channel-only packet rule as receive(_:port:group:) applies.
    @discardableResult
    func receiveTranslatingMIDI2(_ events: UnsafePointer<MIDIEventList>,
                                 port: MIDIPort = .a, group: UInt8? = nil) -> Int {
        Int(neiro_midi_receive_translating(handle, UInt32(port.rawValue), group.map(Int32.init) ?? -1, events))
    }
}
