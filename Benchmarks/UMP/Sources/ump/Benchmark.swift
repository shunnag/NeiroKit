// SPDX-License-Identifier: MIT
import CoreMIDI
import Darwin
import Foundation
import NeiroKit
import NeiroTestSupport

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private let group: UInt8 = 6

private enum Traffic: String, CaseIterable {
    case note, chord, cluster, edits, patch, controls, many
    var count: Int {
        switch self {
        case .chord: return 8
        case .cluster: return 32
        default: return 1
        }
    }

    func words(_ midi2: Bool) -> ([UInt32], Int) {
        var w = [UInt32]()
        func one(_ bytes: [UInt32], _ message: MIDIMessage_64) {
            if midi2 { w.append(message.word0); w.append(message.word1) }
            else { for b in bytes { w.append(0x2600_0000 | b) } }
        }
        if self == .edits {
            for i: UInt32 in 0..<96 {
                let n = UInt32(75 + i % 38)
                one([0xb00b00 | n], MIDI2ControlChange(group, 0, 11, (n << 25) | 0x1ff_ffff))
            }
        }
        if self == .patch || self == .controls || self == .many {
            one([0xb00000, 0xb02000, 0xc00000], MIDI2ProgramChange(group, 0, true, 0, 0, 0))
        }
        if self == .controls || self == .many {
            for i: UInt32 in 0..<(self == .many ? 48 : 1) {
                let n = UInt32(i % 12 + 1)
                one([0xb06500, 0xb06400, 0xb00600 | n, 0xb02619],
                    MIDI2RegisteredControl(group, 0, 0, 0, n << 25 | (25 << 18) | 0x3ffff))
            }
            one([0xb06301, 0xb06220, 0xb00626, 0xb0267f], MIDI2AssignableControl(group, 0, 1, 32, 0x4dff_ffff))
            one([0xe00060], MIDI2PitchBend(group, 0, 0xc003_ffff))
        }
        for i in 0..<count {
            let note = UInt8(69 + i - count / 2)
            one([(0x90006f | (UInt32(note) << 8))], MIDI2NoteOn(group, 0, note, 0, 0, 0xdfff))
        }
        return (w, w.count / (midi2 ? 2 : 1))
    }
}

private func measure(_ live: LiveInstrument, _ traffic: Traffic, _ mode: Int, _ trials: Int,
                     _ us: Double, _ iteration: Int) throws -> (UInt64, Int, Int) {
    let (words, expected) = traffic.words(mode == 2)
    // The longest MIDI 1.0 packet holds 201 words. Allow for the list and packet headers.
    let stride = MemoryLayout<MIDIEventList>.stride
    let size = 20 + words.count * MemoryLayout<UInt32>.size
    let count = (size + stride - 1) / stride
    let capacity = count * stride
    let events = UnsafeMutablePointer<MIDIEventList>.allocate(capacity: count)
    defer { events.deallocate() }
    var ingress = Array(repeating: UInt64.zero, count: trials)
    var total = ingress
    let frames = 64
    var buffer = [Float](repeating: .nan, count: frames * 2)
    var hash: UInt64 = 14695981039346656037
    var first = -1, earliest = Int.max, latest = -1
    var late = 0
    let deadline = Double(frames) * 1e6 / live.sampleRate
    live.panic()
    precondition(live.send(0xb0, 91, 0) && live.send(0xb0, 93, 0))
    do {
        let c = MIDIEventListInit(events, mode == 2 ? ._2_0 : ._1_0)
        precondition(words.count * 4 + 20 <= capacity)
        let p = MIDIEventListAdd(events, capacity, c, 0, words.count, words)
        precondition(events.pointee.numPackets == 1 && p.pointee.wordCount == words.count)
        try buffer.withUnsafeMutableBufferPointer { pcm in
            for i in -64..<trials {
                precondition(live.send(0xb0, 120, 0))
                live.render(into: pcm)
                let start = mach_absolute_time()
                let accepted: Int
                if mode == 0 { accepted = live.receive(events, group: group) }
                else { accepted = live.receiveTranslatingMIDI2(events, group: group) }
                let submitted = mach_absolute_time()
                live.render(into: pcm)
                let stop = mach_absolute_time()
                precondition(accepted == expected && live.overruns == 0)
                if i < 0 { continue }
                ingress[i] = submitted - start
                total[i] = stop - start
                if Double(total[i]) * us > deadline { late += 1 }
                first = -1
                for j in pcm.indices {
                    let sample = pcm[j]
                    precondition(sample.isFinite)
                    if first < 0 && sample != 0 { first = j / 2 }
                    hash = (hash ^ UInt64(sample.bitPattern)) &* 1099511628211
                }
                if first < 0 {
                    throw Failure("No attack in 64 frames at \(Int(live.sampleRate)) Hz for \(traffic.rawValue). Try the generated bank.")
                }
                earliest = min(earliest, first)
                latest = max(latest, first)
            }
        }
    }
    func quantiles(_ ticks: [UInt64]) -> String {
        let sorted = ticks.sorted()
        return [0.5, 0.99, 0.999, 1].map { p in
            String(format: "%.5f", us * Double(sorted[Int(ceil(p * Double(trials))) - 1]))
        }.joined(separator: ",")
    }
    print("\(iteration),\(Int(live.sampleRate)),\(traffic.rawValue),\(mode),\(expected),\(trials),\(quantiles(ingress)),\(quantiles(total)),\(late),\(earliest),\(latest),\(String(hash, radix: 16))")
    return (hash, earliest, latest)
}

@main struct Benchmark {
    static let usage = """
    Usage: ump [--bank PATH] [--trials N] [--rounds N]
           ump --held-controls [--bank PATH] [--rate HZ] [--frames N] [--trials N] [--rounds N]
           ump --held-wind [--bank PATH] [--rate HZ] [--frames N] [--trials N] [--rounds N]
           ump --held-tuning [--bank PATH] [--rate HZ] [--frames N] [--trials N] [--rounds N]
           ump --boundary N
           ump --channel-boundary N
           ump --self-test
    Use --boundary N to race one time-stamped packet against a render callback.
    Use --channel-boundary N to race separate MIDI 1.0 sends and a single batch.
    A split in one packet or one batch fails the command. Separate sends may split.
    By default, run 3 rounds of 4096 trials per input path with a generated sine.
    Supply an SF2 with an audible attack in the first 64 frames of bank 0, program 0.
    Use --held-controls for pedal, filter and expression changes under a held XG chord.
    Use --held-wind to test XG VL breath, expression, filter and touch response.
    Use --held-tuning for 1, 3 and 48 tuning edits under a held chord.
    Choose 48000 or 96000 Hz and a power of two from 16 to 512 frames.
    Defaults are 96000 Hz, 64 frames, 256 trials, 3 rounds. Use native arm64 for CPU timing.
    Times are in microseconds. No MIDI ports or audio devices are opened.
    """

    static func main() {
        do { try run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("ump: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run(_ args: [String]) throws {
        var path: String?
        let suite = args.first.flatMap(HeldChord.Suite.init(rawValue:))
        let held = suite != nil
        var chord = HeldChord(rate: 96_000, frames: 64)
        var trials = held ? 256 : 4096, rounds = 3
        let channels = args.first == "--channel-boundary"
        let boundary = channels || args.first == "--boundary"
        if args == ["--help"] { print(usage); return }
        if boundary {
            guard args.count == 2, let n = Int(args[1]), (1...1_000_000).contains(n) else { invalid() }
            trials = n
        } else if args == ["--self-test"] {
            trials = 8
            rounds = 1
        } else {
            var remaining = args.dropFirst(held ? 1 : 0).makeIterator()
            var seen = Set<String>()
            while let flag = remaining.next() {
                guard let value = remaining.next(), seen.insert(flag).inserted else { invalid() }
                switch flag {
                case "--bank":
                    guard !value.isEmpty else { invalid() }
                    path = value
                case "--rate" where held:
                    guard let n = Int(value), n == 48_000 || n == 96_000 else { invalid() }
                    chord = HeldChord(rate: Double(n), frames: chord.frames)
                case "--frames" where held:
                    guard let n = Int(value), (16...512).contains(n), n.nonzeroBitCount == 1 else { invalid() }
                    chord = HeldChord(rate: chord.rate, frames: n)
                case "--trials":
                    guard let n = Int(value), (1...1_000_000).contains(n) else { invalid() }
                    trials = n
                case "--rounds":
                    guard let n = Int(value), (1...100).contains(n) else { invalid() }
                    rounds = n
                default: invalid()
                }
            }
        }
        let url = path.map { URL(fileURLWithPath: $0) } ??
            FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        if path == nil { try TestSoundFont.data().write(to: url, options: .withoutOverwriting) }
        defer { if path == nil { try? FileManager.default.removeItem(at: url) } }

        let bank = try SoundFont(url: url).preparing([.init(bank: 0, program: 0)])
        if boundary {
            let split = try PacketBoundary.run(bank, trials: trials, channels: channels)
            if split > 0 { throw Failure("Split chords: \(split)") }
            return
        }
        var info = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&info) == KERN_SUCCESS)
        let us = Double(info.numer) / Double(info.denom) / 1_000
        if args == ["--self-test"] {
            chord.report = false
            for test in HeldChord.Suite.allCases {
                try chord.run(bank, trials, rounds, us, suite: test)
            }
        }
        if let suite {
            try chord.run(bank, trials, rounds, us, suite: suite)
            return
        }
        print("round,rate,traffic,mode,messages,trials,send50,send99,send999,sendMax,total50,total99,total999,totalMax,late,first,last,hash")
        for iteration in 0..<rounds {
            for rate in [48_000.0, 96_000.0] {
                for (index, traffic) in Traffic.allCases.enumerated() {
                    var reference: (UInt64, Int, Int)?
                    for i in 0..<3 {
                        // 0 is the original MIDI 1.0 API. Modes 1 and 2
                        // pass each protocol to the translating API.
                        let mode = (iteration + index + i) % 3
                        let live = try LiveInstrument(prepared: bank, sampleRate: rate, trimDefaultDelay: true)
                        let result = try measure(live, traffic, mode, trials, us, iteration)
                        if let reference, result != reference {
                            throw Failure("PCM or onset mismatch at \(Int(rate)) Hz, \(traffic.rawValue), mode \(mode)")
                        }
                        reference = result
                    }
                }
            }
        }
    }

    static func invalid() -> Never {
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        exit(2)
    }
}
