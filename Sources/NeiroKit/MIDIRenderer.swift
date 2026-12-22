// SPDX-License-Identifier: MIT
import Foundation

/// Sample-aligned playback into caller-owned buffers. No wall clock is involved.
public final class MIDIRenderer {
    public let synthesizer: Synthesizer
    public let file: MIDIFile
    public let totalFrames: Int
    public private(set) var position = 0
    public var isFinished: Bool { position == totalFrames }
    private let endOfTrack: Int
    private let eventFrames: [Int]
    /// File-specific port labels. Standard port IDs 0 and 1 map to A and B.
    public let ports: [UInt8: MIDIPort]
    private var index = 0
    private var released = false

    public init(file: MIDIFile, soundFont: SoundFont, sampleRate: Int = 48_000,
                polyphony: Int = 256, tail: TimeInterval = 2) throws {
        synthesizer = try Synthesizer(soundFont: soundFont, sampleRate: sampleRate, polyphony: polyphony)
        self.file = file
        ports = try file.outputPorts()
        let rate = Double(sampleRate)
        guard tail >= 0, let total = Int(exactly: ((file.duration + tail) * rate).rounded()),
              total <= Int.max / 2 else { throw NeiroError.invalidMIDI("Duration out of range.") }
        endOfTrack = Int((file.duration * rate).rounded())
        totalFrames = total
        eventFrames = file.events.map { Int(($0.time * rate).rounded()) }
    }

    public convenience init(file: MIDIFile, soundFont: SoundFont, sampleRate: Int = 48_000,
                            polyphony: Int = 256, tail: TimeInterval = 2,
                            configuration: MIDIConfiguration) throws {
        try self.init(file: file, soundFont: soundFont, sampleRate: sampleRate, polyphony: polyphony, tail: tail)
        try synthesizer.configure(configuration)
    }

    public func rewind() {
        synthesizer.reset()
        position = 0
        index = 0
        released = false
    }

    private func dispatchEvents() {
        while index < eventFrames.count && eventFrames[index] <= position {
            let event = file.events[index]
            synthesizer.send(event.bytes, port: ports[event.port]!)
            index += 1
        }
        if !released && position >= endOfTrack {
            synthesizer.releaseNotes()
            released = true
        }
    }

    /// Writes stereo Float32 PCM. Returns the number of valid frames, with silence
    /// filling any unused part of the caller's buffer at end of playback.
    @discardableResult
    public func render(into buffer: UnsafeMutableBufferPointer<Float>) -> Int {
        precondition(buffer.count.isMultiple(of: 2), "A stereo frame needs two samples")
        let requested = buffer.count / 2
        let done = render(frames: requested) { range in
            let samples = (range.lowerBound * 2)..<(range.upperBound * 2)
            synthesizer.render(into: .init(rebasing: buffer[samples]))
        }
        for i in (2 * done)..<buffer.count { buffer[i] = 0 }
        return done
    }

    /// Renders separate, non-overlapping channels with the same event timing
    /// and end-of-song silence as interleaved rendering.
    @discardableResult
    public func render(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>) -> Int {
        precondition(left.count == right.count, "Stereo channels need equal lengths")
        let done = render(frames: left.count) { range in
            synthesizer.render(left: .init(rebasing: left[range]), right: .init(rebasing: right[range]))
        }
        for i in done..<left.count { left[i] = 0; right[i] = 0 }
        return done
    }

    /// Skips output frames, processing events at the same times as rendering.
    /// Returns the actual distance, clamped to the end of the sequence.
    @discardableResult
    public func advance(frames: Int) -> Int {
        precondition(frames >= 0)
        guard frames != 0 else { return 0 }
        return render(frames: frames) { synthesizer.advance(frames: $0.count) }
    }

    private func render(frames requested: Int, write: (Range<Int>) -> Void) -> Int {
        var done = 0
        dispatchEvents()
        while done < requested && position < totalFrames {
            let next = index < eventFrames.count ? eventFrames[index] : (released ? totalFrames : endOfTrack)
            let n = min(requested - done, next - position)
            write(done..<(done + n))
            position += n
            done += n
            dispatchEvents()
        }
        return done
    }

    /// Renders the whole song as 16-bit PCM WAV without allocating the song in memory.
    /// A successful export occupies 44 + 4 × totalFrames bytes and leaves the
    /// playhead at the end. Existing output files are never replaced.
    public func writeWave(to url: URL) throws {
        guard url.isFileURL, totalFrames <= (Int(UInt32.max) - 36) / 4 else {
            throw NeiroError.output("Expected a local destination and a WAV file below 4 GiB.")
        }
        try Task.checkCancellation()
        // Avoid rendering a second copy of the whole song. Checking the entry
        // itself also catches a dangling link. The final move can still fail
        // if another writer adds the destination during rendering.
        let manager = FileManager.default
        if (try? manager.attributesOfItem(atPath: url.path)) != nil {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        let destination = url.deletingLastPathComponent()
        let temp = destination.appendingPathComponent(".neiro-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temp) }
        var header = Data("RIFF".utf8)
        let size = UInt32(totalFrames * 4), rate = UInt32(synthesizer.sampleRate)
        header.littleEndian(size + 36)
        header.append(contentsOf: "WAVEfmt ".utf8)
        header.littleEndian(UInt32(16))
        header.littleEndian(UInt16(1))
        header.littleEndian(UInt16(2))
        header.littleEndian(rate)
        header.littleEndian(rate * 4)
        header.littleEndian(UInt16(4))
        header.littleEndian(UInt16(16))
        header.append(contentsOf: "data".utf8)
        header.littleEndian(size)
        try header.write(to: temp, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: temp)
        do {
            try writeSamples(to: output)
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try Task.checkCancellation()
        try manager.moveItem(at: temp, to: url)
    }

    private func writeSamples(to output: FileHandle) throws {
        try output.seekToEnd()
        rewind()
        var samples = [Float](repeating: 0, count: 8192)
        var limiter = StereoLimiter(sampleRate: synthesizer.sampleRate)
        var pcm = [Int16](repeating: 0, count: samples.count)
        while !isFinished {
            try Task.checkCancellation()
            let frames = samples.withUnsafeMutableBufferPointer { buffer in
                let count = render(into: buffer)
                limiter.process(UnsafeMutableBufferPointer(rebasing: buffer.prefix(count * 2)))
                return count
            }
            for i in 0..<(frames * 2) {
                let clipped = min(32767, max(-32768, (samples[i] * 32768).rounded()))
                pcm[i] = Int16(clipped).littleEndian
            }
            try pcm.withUnsafeBytes { try output.write(contentsOf: $0.prefix(frames * 4)) }
        }
    }
}

private extension Data {
    mutating func littleEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
