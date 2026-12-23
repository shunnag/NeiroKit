// SPDX-License-Identifier: MIT
import CoreMIDI
import Darwin
import Foundation
import NeiroKit

// Compare physical CC sequences with one MIDI 2.0 Registered Controller
// per edit. All controllers and the final note share one packet timestamp.
struct HeldTuning {
    let rate: Double
    let frames: Int
    var report = true
    private static let group: UInt8 = 6

    private struct Packet {
        var words: [UInt32] = []
        var count = 0

        init(midi2: Bool, edits: Int, hit: Bool) {
            func append(_ bytes: [UInt32], _ pair: MIDIMessage_64) {
                if midi2 {
                    words.append(pair.word0)
                    words.append(pair.word1)
                    count += 1
                } else {
                    for b in bytes { words.append(0x2600_0000 | b) }
                    count += bytes.count
                }
            }
            for i in 0..<edits {
                let index = UInt32(i % 3)
                let high = UInt32([2, 65, 62][i % 3] + (i / 3) % 7)
                let low = UInt32((i * 17 + 31) % 96)
                let value = high << 25 | low << 18
                append([0xb06500, 0xb06400 | index, 0xb00600 | high, 0xb02600 | low],
                       MIDI2RegisteredControl(HeldTuning.group, 0, 0, UInt8(index), value))
            }
            // Use a separate channel so a repeated key on the first
            // channel cannot terminate a held note.
            if hit {
                append([0x91456f], MIDI2NoteOn(HeldTuning.group, 1, 69, 0, 0, 0xdfff))
            }
        }

        func withList<T>(midi2: Bool, _ body: (UnsafeMutablePointer<MIDIEventList>) throws -> T) rethrows -> T {
            let stride = MemoryLayout<MIDIEventList>.stride
            let size = 20 + MemoryLayout<UInt32>.size * words.count
            let n = (size + stride - 1) / stride
            let list = UnsafeMutablePointer<MIDIEventList>.allocate(capacity: n)
            defer { list.deallocate() }
            let initial = MIDIEventListInit(list, midi2 ? ._2_0 : ._1_0)
            let added = MIDIEventListAdd(list, n * stride, initial, 0, words.count, words)
            precondition(list.pointee.numPackets == 1 && added.pointee.wordCount == words.count)
            return try body(list)
        }
    }

    private func prepare(_ live: LiveInstrument, _ keys: Int, _ pcm: UnsafeMutableBufferPointer<Float>) {
        live.panic()
        for channel: UInt8 in 0...1 {
            precondition(live.send(0xb0 | channel, 91, 0) && live.send(0xb0 | channel, 93, 0))
        }
        // A bend away from center makes the sensitivity changes audible.
        precondition(live.send(0xe0, 0, 96))
        for i in 0..<keys {
            precondition(live.send(0x90, UInt8(60 + i - keys / 2), 96))
        }
        // Hold the same notes for 256 samples at 96 kHz or 128 at
        // 48 kHz, even when the measured block is larger than that.
        var left = Int(rate) / 375
        while left > 0 {
            let n = min(frames, left)
            live.render(into: .init(start: pcm.baseAddress, count: 2 * n))
            left -= n
        }
    }

    private func measure(_ bank: SoundFont, _ keys: Int, _ edits: Int, _ midi2: Bool,
                         _ trials: Int, _ iteration: Int, _ us: Double) throws -> (UInt64, Int) {
        let live = try LiveInstrument(prepared: bank, sampleRate: rate, polyphony: 256, trimDefaultDelay: true)
        let backing = Packet(midi2: midi2, edits: edits, hit: false)
        let attack = Packet(midi2: midi2, edits: edits, hit: true)
        var reference = [Float](repeating: .nan, count: 2 * frames)
        backing.withList(midi2: midi2) { events in
            reference.withUnsafeMutableBufferPointer { pcm in
                prepare(live, keys, pcm)
                precondition(live.receiveTranslatingMIDI2(events, group: Self.group) == backing.count)
                live.render(into: pcm)
            }
        }
        guard reference.allSatisfy(\.isFinite), keys == 0 || reference.contains(where: { $0 != 0 }) else {
            throw Failure("Silent or invalid backing. Try the generated bank.")
        }
        var output = [Float](repeating: .nan, count: reference.count)
        var times = [UInt64](repeating: 0, count: trials)
        var cpu = times
        var late = 0, lateCPU = 0, both = 0
        let budget = Double(frames) * 1_000_000 / rate
        var hash: UInt64 = 14695981039346656037
        var onset: Int?
        try attack.withList(midi2: midi2) { events in
            try output.withUnsafeMutableBufferPointer { pcm in
                for trial in -8..<trials {
                    prepare(live, keys, pcm)
                    let charged = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    let start = mach_absolute_time()
                    let accepted = live.receiveTranslatingMIDI2(events, group: Self.group)
                    live.render(into: pcm)
                    let wall = mach_absolute_time() - start
                    let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - charged
                    precondition(accepted == attack.count && live.overruns == 0)
                    if trial < 0 { continue }
                    times[trial] = wall
                    cpu[trial] = thread
                    if Double(wall) * us > budget {
                        late += 1
                        if Double(thread) / 1_000 > budget { both += 1 }
                    }
                    if Double(thread) / 1_000 > budget { lateCPU += 1 }
                    var first: Int?
                    for j in pcm.indices {
                        let sample = pcm[j]
                        precondition(sample.isFinite)
                        if first == nil && sample != reference[j] { first = j / 2 }
                        hash = (hash ^ UInt64(sample.bitPattern)) &* 1099511628211
                    }
                    guard let first, onset == nil || onset == first else {
                        throw Failure("Missing or variable attack at \(keys) keys, \(edits) edits. Try the generated bank.")
                    }
                    onset = first
                }
            }
        }
        func describe(_ values: [UInt64], _ unit: Double) -> String {
            let sorted = values.sorted()
            let mean = values.reduce(0.0) { $0 + Double($1) } / Double(trials)
            let p99 = Int(ceil(0.99 * Double(trials))) - 1
            return [mean, Double(sorted[p99]), Double(sorted[trials - 1])].map {
                String(format: "%.5f", $0 * unit)
            }.joined(separator: ",")
        }
        if report {
            let time = describe(times, us), charge = describe(cpu, 0.001)
            print("\(iteration),\(Int(rate)),\(frames),\(keys),\(edits),\(midi2 ? 2 : 1),\(attack.count),\(trials),\(time),\(charge),\(late),\(lateCPU),\(both),\(onset!),\(String(hash, radix: 16))")
        }
        return (hash, onset!)
    }

    func run(_ bank: SoundFont, _ trials: Int, _ rounds: Int, _ us: Double) throws {
        if report {
            print("round,rate,frames,keys,edits,midi,messages,trials,mean,p99,max,cpu,cpu99,cpuMax,late,lateCPU,both,onset,hash")
        }
        for iteration in 0..<rounds {
            for keys in [0, 1, 8, 32, 96] {
                for edits in [1, 3, 48] {
                    let reverse = (iteration + keys + edits) % 2 == 1
                    let a = try measure(bank, keys, edits, reverse, trials, iteration, us)
                    let b = try measure(bank, keys, edits, !reverse, trials, iteration, us)
                    if a != b { throw Failure("PCM or onset mismatch at \(keys) keys, \(edits) edits") }
                }
            }
        }
    }
}
