// SPDX-License-Identifier: MIT
import CoreMIDI
import Darwin
import Dispatch
import NeiroKit
import Synchronization

// Intentionally race the producer against a render boundary. The fraction
// of split chords in this workload is not a typical concert error rate.
enum PacketBoundary {
    private final class Gate: Sendable {
        let ready = Atomic<Int>(0)
        let start = Atomic<Int>(0)
        let done = Atomic<Int>(0)

        // Only the test harness spins. Yield if one worker is descheduled.
        @inline(__always)
        func wait(_ counter: borrowing Atomic<Int>, for turn: Int) {
            var polls = 0
            while counter.load(ordering: .acquiring) < turn {
                polls &+= 1
                if polls & 0xffff == 0 { sched_yield() }
            }
        }
    }

    static func run(_ bank: SoundFont, trials: Int) throws -> Int {
        var split = 0
        print("protocol,keys,frames,trials,allFirst,allNext,split,unmatched,prefixHistogram")
        for keys in [1, 2, 8, 24] {
            for midi2 in [false, true] {
                split += try race(bank, midi2: midi2, keys: keys, trials: trials)
            }
        }
        return split
    }

    private static func chord(_ keys: Int, midi2: Bool) -> [UInt32] {
        var words = [UInt32]()
        for i in 0..<keys {
            let key = UInt8(39 + (i * 7) % 53)
            if midi2 {
                let note = MIDI2NoteOn(0, 0, key, 0, 0, 0xb800)
                words += [note.word0, note.word1]
            } else {
                words.append(0x2090_005c | (UInt32(key) << 8))
            }
        }
        return words
    }

    private static func send(_ live: LiveInstrument, _ midi2: Bool, _ words: [UInt32]) {
        if words.isEmpty { return }
        precondition(words.count <= 48)
        var storage = MIDIEventList()
        let n = withUnsafeMutablePointer(to: &storage) { list in
            let first = MIDIEventListInit(list, midi2 ? ._2_0 : ._1_0)
            let packet = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, first, 1, words.count, words)
            precondition(packet.pointee.wordCount == words.count && list.pointee.numPackets == 1)
            return live.receiveTranslatingMIDI2(list, group: 0)
        }
        precondition(n == words.count / (midi2 ? 2 : 1))
    }

    private static func race(_ bank: SoundFont, midi2: Bool, keys: Int, trials: Int) throws -> Int {
        let frames = 64
        let live = try LiveInstrument(prepared: bank, sampleRate: 96_000, polyphony: 128,
                                      trimDefaultDelay: true, configuration: .init(profile: .gm))
        let words = chord(keys, midi2: midi2)
        let pcm = UnsafeMutableBufferPointer<Float>.allocate(capacity: 4 * frames)
        defer { pcm.deallocate() }
        let first = UnsafeMutableBufferPointer(rebasing: pcm[..<(frames * 2)])
        let second = UnsafeMutableBufferPointer(rebasing: pcm[(frames * 2)...])
        func reset() {
            live.panic()
            live.render(into: first, at: 1)
            precondition(first.allSatisfy { $0 == 0 })
        }
        // Exact stereo samples identify every possible prefix of the packet
        // that could have reached the first block. Verify all are distinct.
        var reference = [[UInt32]: Int]()
        for i in 0...keys {
            reset()
            let n = i * (midi2 ? 2 : 1)
            send(live, midi2, Array(words.prefix(n)))
            live.render(into: first, at: 1)
            send(live, midi2, Array(words.dropFirst(n)))
            live.render(into: second, at: 1)
            precondition(pcm.allSatisfy { $0.isFinite })
            let bits = pcm.map(\.bitPattern)
            precondition(reference[bits] == nil)
            reference[bits] = i
        }

        // Vary the lead of the sender by about 42 ns at a time. Cycle
        // through all 53 offsets, including no lead, in a permuted order.
        var info = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&info) == KERN_SUCCESS)
        let delays = (0..<53).map { UInt64($0) * 125 * UInt64(info.denom) / (3 * UInt64(info.numer)) }
        let gate = Gate(), producer = DispatchGroup()
        producer.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { producer.leave() }
            for i in 1...trials {
                gate.ready.store(i, ordering: .releasing)
                gate.wait(gate.start, for: i)
                send(live, midi2, words)
                gate.done.store(i, ordering: .releasing)
            }
        }

        var histogram = [Int](repeating: 0, count: keys + 1)
        var unmatched = 0
        for i in 1...trials {
            reset()
            gate.wait(gate.ready, for: i)
            let delay = delays[(i * 7) % delays.count]
            let until = mach_absolute_time() &+ delay
            gate.start.store(i, ordering: .releasing)
            if delay > 0 { while mach_absolute_time() < until {} }
            live.render(into: first, at: 1)
            gate.wait(gate.done, for: i)
            live.render(into: second, at: 1)
            if let prefix = reference[pcm.map(\.bitPattern)] { histogram[prefix] += 1 }
            else { unmatched += 1 }
        }
        producer.wait()
        let split = histogram[1..<keys].reduce(0, +)
        let counts = histogram.map(String.init).joined(separator: "|")
        print("\(midi2 ? 2 : 1),\(keys),\(frames),\(trials),\(histogram[keys]),\(histogram[0]),\(split),\(unmatched),\(counts)")
        precondition(live.overruns == 0 && histogram.reduce(0, +) == trials && unmatched == 0)
        return split
    }
}
