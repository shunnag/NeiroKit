// SPDX-License-Identifier: MIT
import Dispatch
import NeiroCore

// The caller owns the fixed-preset fixture until all concurrent submissions
// return. Only the test's calling thread is allowed to inspect the schedule.
enum PacketInputChecks {
    private struct Input: @unchecked Sendable {
        let handle: OpaquePointer
    }

    static func run(_ handle: OpaquePointer) {
        let live = UnsafeMutablePointer<Live>(handle)
        let q = live.pointee.schedule
        let time: UInt64 = 0x1234_5678_9abc_def0
        let limit = Live.capacity
        precondition(q.pointee.count == 0 && neiro_live_overruns(handle) == 0)

        // The scalar control submits only one channel message per packet.
        // Include unaligned loads and packets larger than the inline words
        // in Core MIDI's variable-sized list.
        func read(_ words: [UInt32], _ midi2: Bool, _ scalar: Bool, _ port: UInt32,
                  _ group: Int32, _ offset: Int) -> [Event] {
            let stride = midi2 ? 2 : 1
            let size = scalar ? stride : words.count
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: words.count * 4 + 3, alignment: 4)
            defer { bytes.deallocate() }
            words.withUnsafeBytes { (bytes + offset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            let order = q.pointee.read
            var accepted: UInt32 = 0
            var i = 0
            while i < words.count {
                let p = UnsafeRawPointer(bytes + offset + i * 4)
                accepted += midi2 ? receiveMIDI2Words(handle, port, group, p, UInt32(size), time)
                                  : receiveWords(handle, port, group, p, UInt32(size), time)
                i += size
            }
            live.pointee.collect(1)
            precondition(q.pointee.count == Int(accepted))
            var result = [Event]()
            while q.pointee.count > 0 {
                let event = q.pointee.pending[q.pointee.head]
                precondition(event.time == time && event.order == order &+ UInt64(result.count))
                precondition(event.generation == q.pointee.playing)
                result.append(event)
                q.pointee.pop()
            }
            return result
        }
        let one: [UInt32] = [0x2090_3c00, 0x2080_407f, 0x20a0_4521, 0x20b0_0b7f, 0x20c0_3100,
                             0x20d0_7700, 0x20e0_403c, 0x2090_407f]
        let two: [UInt32] = [0x4090_3c03, 0x4080_407f, 0x40a0_4521, 0x40b0_0b7f, 0x40c0_0001,
                             0x40d0_7700, 0x40e0_403c, 0x4090_407f, 0x4020_0102, 0x4030_7907]
        var comparisons = 0
        for midi2 in [false, true] {
            let headers = midi2 ? two : one
            for n in [1, 2, 3, 8, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 511, 512, 513, limit - 1, limit] {
                var words = [UInt32]()
                for i in 0..<n {
                    let group = UInt32((i * 7) & 15), channel = UInt32((i / 3) & 15)
                    words.append(headers[i % headers.count] | (group << 24) | (channel << 16))
                    if midi2 { words.append(UInt32(truncatingIfNeeded: i * 5_234_597)) }
                }
                for group: Int32 in [-1, 0, 7, 15] {
                    for port: UInt32 in [0, 1] {
                        let expected = read(words, midi2, true, port, group, 0)
                        for offset in 0...3 {
                            let actual = read(words, midi2, false, port, group, offset)
                            precondition(actual.count == expected.count)
                            for (a, b) in zip(expected, actual) {
                                precondition(a.route == b.route && a.status == b.status && a.a == b.a)
                                precondition(a.b == b.b && a.trailing == b.trailing)
                            }
                            comparisons += 1
                        }
                    }
                }
            }
        }
        precondition(neiro_live_overruns(handle) == 0)

        // Simultaneous producers fill the entire ring, in an unspecified
        // order. Every group must occupy consecutive tickets in source order.
        let sample: [UInt8] = [0xc0, 1]
        precondition(neiro_live_send_channels(nil, 0, sample, sample.count, time) == 0)
        precondition(neiro_live_send_channels(handle, 2, sample, sample.count, time) == 0)
        precondition(neiro_live_send_channels(handle, 0, nil, 2, time) == 0)
        precondition(neiro_live_send_channels(handle, 1, sample, 0, time) == 0)
        precondition(neiro_live_send_channels(handle, 0, sample, Int.max, time) == 0)
        precondition(neiro_live_overruns(handle) == 0)
        let input = Input(handle: handle)
        for round in 0..<32 {
            _ = read([one[0]], false, false, 0, -1, 0) // vary the wrap point
            let start = q.pointee.read
            let senders = 32, width = limit / senders
            DispatchQueue.concurrentPerform(iterations: senders) { id in
                let midi2 = (round + id) % 2 == 0
                let velocity = UInt32(64 + id)
                // Mix raw batches and both Core MIDI protocols in one ring.
                if (round + id) % 3 == 0 {
                    var bytes: [UInt8] = []
                    for i in 0..<width { bytes += [0x90, UInt8(i), UInt8(velocity)] }
                    let ok = bytes.withUnsafeBufferPointer {
                        neiro_live_send_channels(input.handle, midi2 ? 1 : 0, $0.baseAddress, $0.count, time)
                    }
                    precondition(ok == 1)
                    return
                }
                var words = [UInt32]()
                for i in 0..<width {
                    let pitch = UInt32(i) << 8
                    if midi2 { words += [0x4090_0000 | pitch, velocity << 25] }
                    else { words.append(0x2090_0000 | pitch | velocity) }
                }
                let n = words.withUnsafeBytes { raw in
                    let count = UInt32(raw.count / 4)
                    if midi2 { return receiveMIDI2Words(input.handle, 1, -1, raw.baseAddress!, count, time) }
                    return receiveWords(input.handle, 0, -1, raw.baseAddress!, count, time)
                }
                precondition(n == width)
            }
            live.pointee.collect(1)
            precondition(q.pointee.count == limit && neiro_live_overruns(handle) == 0)
            var seen = Set<Int>()
            for packet in 0..<senders {
                let velocity = q.pointee.pending[q.pointee.head].b
                let id = Int(velocity) - 64
                precondition((0..<senders).contains(id) && seen.insert(id).inserted)
                for i in 0..<width {
                    let event = q.pointee.pending[q.pointee.head]
                    precondition(event.time == time && event.order == start &+ UInt64(packet * width + i))
                    precondition(event.status == 0x90 && event.a == i && event.b == velocity)
                    precondition(event.port == ((round + id) % 2 == 0 ? 1 : 0))
                    q.pointee.pop()
                }
            }
        }
        print("Matched \(comparisons) channel packets and 32 full queues with 32 senders")
    }
}
