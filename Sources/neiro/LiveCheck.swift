// SPDX-License-Identifier: MIT
import Darwin
import Foundation
import NeiroKit

enum TimingTrials {
    case count(Int)
    case input

    init?(_ value: String) {
        if value == "stdin" { self = .input }
        else if let n = Int(value), (1...1000).contains(n) { self = .count(n) }
        else { return nil }
    }

    // Keep synchronization outside both passes. The parent can alternate
    // two builds on the same prepared song with one blank line per trial.
    func run(_ trial: () throws -> Void) throws {
        switch self {
        case .count(let n):
            for _ in 0..<n { try trial() }
        case .input:
            while true {
                guard fflush(nil) == 0 else { throw NeiroError.output("Cannot write timing results.") }
                var next: UInt8 = 0
                let received = Darwin.read(STDIN_FILENO, &next, 1)
                if received == 0 { return }
                if received < 0 && errno == EINTR { continue }
                guard received > 0 else { throw NeiroError.output("Cannot read trial request.") }
                guard next == 10 else { throw NeiroError.output("Send one newline per trial.") }
                try trial()
            }
        }
    }
}

// A timestamped input stream shared by the correctness and timing passes.
// Use rounded audio frames first, then convert to host ticks just once.
struct LiveSequence {
    let file: MIDIFile
    let ports: [UInt8: MIDIPort]
    let rate: Int
    let total: Int
    let ticksPerFrame: Double
    var event = 0
    var sysEx = 0

    init(_ reference: MIDIRenderer, rate: Int) throws {
        file = reference.file
        ports = reference.ports
        total = reference.totalFrames
        self.rate = rate
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS else { throw NeiroError.output("Clock unavailable.") }
        ticksPerFrame = 1e9 * Double(base.denom) / (Double(rate) * Double(base.numer))
        guard let end = UInt64(exactly: (Double(total) * ticksPerFrame).rounded()),
              end < UInt64.max - 1_000_000 else { throw NeiroError.invalidMIDI("Host timestamp overflow.") }
    }

    func stamp(_ frame: Int) -> UInt64 {
        1_000_000 + UInt64((Double(frame) * ticksPerFrame).rounded())
    }

    mutating func send(to live: LiveInstrument, before limit: Int) throws {
        while event < file.events.count {
            let e = file.events[event]
            let index = Int((e.time * Double(rate)).rounded())
            if index >= limit { break }
            let bytes = e.bytes, port = ports[e.port]!
            let ok: Bool
            if bytes[0] == 0xf0 {
                ok = live.sendSystemExclusive(bytes, port: port, at: stamp(index))
                sysEx += 1
            } else {
                ok = live.send(bytes[0], bytes[1], bytes.count == 3 ? bytes[2] : 0, port: port, at: stamp(index))
            }
            guard ok else { throw NeiroError.output("Rejected MIDI event \(event) at frame \(index).") }
            event += 1
        }
    }
}

// Compare the same events through the mapped SMF renderer and through a
// prepared instrument receiving message timestamps. No audio device or file.
struct LiveCheck {
    let file: MIDIFile
    let bank: SoundFont
    let configuration: MIDIConfiguration
    let polyphony: Int
    let rate: Int

    private func prepare() throws -> SoundFont {
        for event in file.events {
            guard let first = event.bytes.first else {
                throw NeiroError.invalidMIDI("Expected a complete MIDI message.")
            }
            if first == 0xf0 {
                guard event.bytes.last == 0xf7 else {
                    throw NeiroError.invalidMIDI("This check expects one complete SysEx per event.")
                }
            } else if !(0x80...0xef).contains(first) ||
                        event.bytes.count != (first & 0xe0 == 0xc0 ? 2 : 3) {
                throw NeiroError.invalidMIDI("Expected a channel message or a complete SysEx.")
            }
        }
        return try bank.preparing(for: file, configuration: configuration, maximumSampleBytes: 512 * 1024 * 1024)
    }

    func run(measuring size: Int?, traceCPU: Bool, trials: TimingTrials) throws {
        let ref = try MIDIRenderer(file: file, soundFont: bank, sampleRate: rate,
                                   polyphony: polyphony, tail: 0, configuration: configuration)
        let ready = try prepare()
        let live = try LiveInstrument(prepared: ready, sampleRate: Double(rate), polyphony: polyphony,
                                      configuration: configuration)
        guard ref.totalFrames > 0 else { throw NeiroError.invalidMIDI("No frames to compare.") }
        let input = try LiveSequence(ref, rate: rate)
        var stream = input
        let sizes = [31, 64, 127, 512, 63, 257, 1024, 192]
        var expected = [Float](repeating: 0, count: 2048)
        var actual = expected
        var block = 0, differences = 0, first = -1
        var peak: Float = 0, maxError: Float = 0
        var hash: UInt64 = 14695981039346656037
        while !ref.isFinished {
            let start = ref.position
            let frames = min(sizes[block % sizes.count], ref.totalFrames - start)
            let time = input.stamp(start)
            try stream.send(to: live, before: start + frames)
            let n = expected.withUnsafeMutableBufferPointer {
                ref.render(into: .init(rebasing: $0.prefix(2 * frames)))
            }
            guard n == frames && n > 0 else { throw NeiroError.output("Incomplete reference render.") }
            actual.withUnsafeMutableBufferPointer {
                live.render(into: .init(rebasing: $0.prefix(2 * n)), at: time)
            }
            for i in 0..<(2 * frames) {
                let x = expected[i], y = actual[i]
                guard x.isFinite, y.isFinite else { throw NeiroError.output("Nonfinite sample.") }
                peak = max(peak, abs(x))
                hash = (hash ^ UInt64(x.bitPattern)) &* 1099511628211
                if x.bitPattern != y.bitPattern {
                    if first < 0 { first = start + i / 2 }
                    differences += 1
                    maxError = max(maxError, abs(x - y))
                }
            }
            block += 1
        }
        print("frames=\(ref.position) messages=\(stream.event) sysex=\(stream.sysEx) presets=\(ready.presets.count) " +
              "bytes=\(ready.preparedSampleBytes) peak=\(peak) hash=\(String(hash, radix: 16)) " +
              "diff=\(differences) first=\(first) max=\(maxError) overruns=\(live.overruns) " +
              "polyphony=\(polyphony)")
        guard differences == 0 && live.overruns == 0 else { throw NeiroError.output("Live playback mismatch.") }
        if let size {
            try trials.run {
                try measure(input, ready: ready, frames: size, expected: hash, messages: stream.event,
                            traceCPU: traceCPU)
            }
        }
    }
}
