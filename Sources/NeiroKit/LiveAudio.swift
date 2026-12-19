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

    /// Forward an existing Core MIDI MIDI 1.0 list, preserving packet timestamps.
    /// Counts accepted channel voice messages, Active Sensing and SysEx7
    /// packets. Transport clocks can renew a monitored port. A fragmented
    /// SysEx can account for several packets. The
    /// list is borrowed. A fixed-preset instrument ignores SysEx.
    @discardableResult
    func receive(_ events: UnsafePointer<MIDIEventList>, port: MIDIPort = .a, group: UInt8? = nil) -> Int {
        Int(neiro_midi_receive(handle, UInt32(port.rawValue), group.map(Int32.init) ?? -1, events))
    }
}
