// SPDX-License-Identifier: MIT
import AVFAudio

private extension AVAudioPCMBuffer {
    /// Validate everything before advancing a synth or changing the buffer length.
    func channels(for sampleRate: Int, frames: AVAudioFrameCount) throws
        -> UnsafePointer<UnsafeMutablePointer<Float>> {
        guard format.commonFormat == .pcmFormatFloat32, format.channelCount == 2,
              format.sampleRate == Double(sampleRate), frames <= frameCapacity,
              let data = floatChannelData else {
            throw NeiroError.output("Expected a stereo Float32 buffer with matching rate and sufficient capacity.")
        }
        return data
    }
}

public extension Synthesizer {
    /// Writes interleaved or planar stereo Float32 PCM, setting frameLength.
    /// Defaults to the full capacity. Prepare buffers on a serial producer
    /// before scheduling them, because the bank may need to read from disk.
    func render(into buffer: AVAudioPCMBuffer, frames: AVAudioFrameCount? = nil) throws {
        let count = frames ?? buffer.frameCapacity
        let channels = try buffer.channels(for: sampleRate, frames: count)
        if buffer.format.isInterleaved {
            render(into: .init(start: channels[0], count: 2 * Int(count)))
        } else {
            render(left: .init(start: channels[0], count: Int(count)),
                   right: .init(start: channels[1], count: Int(count)))
        }
        buffer.frameLength = count
    }

    /// Adds to the existing frameLength without clipping or changing its length.
    func mix(into buffer: AVAudioPCMBuffer) throws {
        let channels = try buffer.channels(for: sampleRate, frames: buffer.frameLength)
        let count = Int(buffer.frameLength)
        if buffer.format.isInterleaved {
            mix(into: UnsafeMutableBufferPointer(start: channels[0], count: 2 * count))
        } else {
            mix(left: .init(start: channels[0], count: count), right: .init(start: channels[1], count: count))
        }
    }
}

public extension MIDIRenderer {
    /// Writes up to the requested number of frames, defaulting to frameCapacity.
    /// The final buffer can be short. Schedule only buffers with nonzero frameLength.
    @discardableResult
    func render(into buffer: AVAudioPCMBuffer, frames: AVAudioFrameCount? = nil) throws -> Int {
        let requested = frames ?? buffer.frameCapacity
        let channels = try buffer.channels(for: synthesizer.sampleRate, frames: requested)
        let count: Int
        if buffer.format.isInterleaved {
            count = render(into: .init(start: channels[0], count: 2 * Int(requested)))
        } else {
            count = render(left: .init(start: channels[0], count: Int(requested)),
                           right: .init(start: channels[1], count: Int(requested)))
        }
        buffer.frameLength = AVAudioFrameCount(count)
        return count
    }
}
