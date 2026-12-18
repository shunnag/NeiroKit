// SPDX-License-Identifier: MIT
import Darwin
import Foundation
import NeiroKit

// Compare the same events through the mapped SMF renderer and through a
// prepared instrument receiving message timestamps. No audio device or file.
struct LiveCheck {
    private let rate = 48_000
    let file: MIDIFile
    let bank: SoundFont
    let configuration: MIDIConfiguration

    private func frame(_ seconds: Double) -> Int { Int((seconds * Double(rate)).rounded()) }

    // Capture actual program destinations instead of guessing the SF2 bank
    // numbering. Include initial presets and any edits addressed by SysEx.
    private func prepare(_ ports: [UInt8: MIDIPort]) throws -> SoundFont {
        let inspect = try Synthesizer(soundFont: bank, configuration: configuration)
        var targets = Set(configuration.mappings.compactMap(\.target))
        func collect() {
            for port in MIDIPort.allCases {
                for ch in UInt8(0)...15 {
                    if let target = inspect.selection(channel: ch, port: port)?.target { targets.insert(target) }
                }
            }
        }
        collect()
        for event in file.events {
            guard let first = event.bytes.first, let port = ports[event.port] else {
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
            if first < 0xa0 { continue }
            inspect.send(event.bytes, port: port)
            if first == 0xf0 || first & 0xf0 == 0xc0 { collect() }
        }
        guard !targets.isEmpty else { throw NeiroError.invalidSoundFont("No selected presets.") }
        return try bank.preparing(Array(targets), maximumSampleBytes: 512 * 1024 * 1024)
    }

    func run() throws {
        let ref = try MIDIRenderer(file: file, soundFont: bank, sampleRate: rate,
                                   polyphony: 256, tail: 0, configuration: configuration)
        let ready = try prepare(ref.ports)
        let live = try LiveInstrument(prepared: ready, sampleRate: Double(rate), polyphony: 256,
                                      configuration: configuration)
        guard ref.totalFrames > 0 else { throw NeiroError.invalidMIDI("No frames to compare.") }
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS else { throw NeiroError.output("Clock unavailable.") }
        let ticks = 1e9 * Double(base.denom) / (Double(rate) * Double(base.numer))
        guard let end = UInt64(exactly: (Double(ref.totalFrames) * ticks).rounded()),
              end < UInt64.max - 1_000_000 else { throw NeiroError.invalidMIDI("Host timestamp overflow.") }
        func stamp(_ index: Int) -> UInt64 {
            1_000_000 + UInt64((Double(index) * ticks).rounded())
        }
        let sizes = [31, 64, 127, 512, 63, 257, 1024, 192]
        var expected = [Float](repeating: 0, count: 2048)
        var actual = expected
        var event = 0, sysEx = 0, block = 0, differences = 0, first = -1
        var peak: Float = 0, maxError: Float = 0
        var hash: UInt64 = 14695981039346656037
        while !ref.isFinished {
            let start = ref.position
            let frames = min(sizes[block % sizes.count], ref.totalFrames - start)
            let time = stamp(start)
            while event < file.events.count {
                let e = file.events[event]
                let index = frame(e.time)
                if index >= start + frames { break }
                let bytes = e.bytes, port = ref.ports[e.port]!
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
        print("frames=\(ref.position) messages=\(event) sysex=\(sysEx) presets=\(ready.presets.count) " +
              "bytes=\(ready.preparedSampleBytes) peak=\(peak) hash=\(String(hash, radix: 16)) " +
              "diff=\(differences) first=\(first) max=\(maxError) overruns=\(live.overruns)")
        guard differences == 0 && live.overruns == 0 else { throw NeiroError.output("Live playback mismatch.") }
    }
}
