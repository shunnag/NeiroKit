// SPDX-License-Identifier: MIT
import Synchronization

// Stream 0/1 is reserved for fully framed submissions. Streams 2...33
// distinguish all sixteen UMP groups on both ports, even with no filter.
// Pack a SysEx7 fragment into the same 32-byte slot as a note. Only the
// render thread assembles packets, in timestamp and then ticket order.
extension Event {
    static func fragment(_ time: UInt64, _ stream: UInt8, _ form: UInt8,
                         _ count: UInt8, _ data: UInt64) -> Event {
        Event(time: time, route: stream | (form << 6), status: 0xf0 | count,
              a: UInt8(truncatingIfNeeded: data >> 40), b: UInt8(truncatingIfNeeded: data >> 32),
              trailing: UInt32(truncatingIfNeeded: data))
    }
}

struct ExclusiveInput {
    private let bytes: UnsafeMutablePointer<UInt8>?
    private var lengths = SIMD64<Int16>(repeating: -1)

    init(_ storage: Storage, enabled: Bool) throws {
        bytes = enabled ? try storage.buffer(repeating: UInt8(0), count: 34 * MIDIStream.capacity).baseAddress : nil
    }

    mutating func reset() { lengths = .init(repeating: -1) }
    mutating func disconnect(_ ports: UInt8) {
        for i in 0..<34 where ports & (1 << (i & 1)) != 0 { lengths[i] = -1 }
    }
    mutating func cancel(_ stream: Int) { lengths[stream] = -1 }

    // The result borrows the input storage until the next event is read.
    mutating func consume(_ event: Event) -> Payload? {
        let index = event.stream, form = event.route >> 6, n = Int(event.status & 15)
        guard let bytes, index < 34 else { return nil }
        let previous = form <= 1 ? 0 : Int(lengths[index])
        cancel(index)
        if n > 6 || previous < 0 || previous + n > MIDIStream.capacity { return nil }
        let buffer = bytes + index * MIDIStream.capacity
        let payload = (UInt64(event.a) << 40) | (UInt64(event.b) << 32) | UInt64(event.trailing)
        for i in 0..<n {
            buffer[previous + i] = UInt8(truncatingIfNeeded: payload >> ((5 - i) * 8))
        }
        if form == 0 || form == 3 { return Payload(bytes: UnsafePointer(buffer), count: previous + n) }
        lengths[index] = Int16(previous + n)
        return nil
    }
}

extension Live {
    // UMP status 0/1/2/3 means complete/start/continue/end. A bad fragment
    // must invalidate the corresponding partial message on the consumer.
    func submitFragment(_ time: UInt64, _ stream: UInt8, _ first: UInt32, _ second: UInt32) -> Bool {
        guard fixed == nil else { return false }
        let form = UInt8((first >> 20) & 15), n = UInt8((first >> 16) & 15)
        let data = (UInt64(first & 0xffff) << 32) | UInt64(second)
        if form > 3 || n > 6 || data & 0x8080_8080_8080 != 0 || data << (16 + 8 * n) != 0 {
            cancelFragment(time, stream)
            return false
        }
        return submit(.fragment(time, stream, form, n, data))
    }

    func cancelFragment(_ time: UInt64, _ stream: UInt8) {
        if fixed == nil { _ = submit(.fragment(time, stream, 0, 7, 0)) }
    }

    func submitExclusive(_ port: UInt8, _ bytes: UnsafePointer<UInt8>, _ count: Int, _ time: UInt64) -> Bool {
        guard fixed == nil, (3...(MIDIStream.capacity + 2)).contains(count),
              bytes[0] == 0xf0, bytes[count - 1] == 0xf7 else { return false }
        for i in 1..<(count - 1) where bytes[i] >= 128 { return false }
        let length = count - 2, packets = (length + 5) / 6
        let epoch = generation.load(ordering: .acquiring)
        guard let first = reserve(UInt64(packets)) else { return false }
        // Publish the first ticket last. A racing consumer either sees
        // the complete message or defers it, never a partial submission.
        var index = packets
        while index > 0 {
            index -= 1
            let offset = index * 6, n = min(6, length - offset)
            var data: UInt64 = 0
            for i in 0..<n {
                data |= UInt64(bytes[1 + offset + i]) << ((5 - i) * 8)
            }
            let form: UInt8 = packets == 1 ? 0 : index == 0 ? 1 : index == packets - 1 ? 3 : 2
            var event = Event.fragment(time, port, form, UInt8(n), data)
            event.order = first &+ UInt64(index)
            event.generation = epoch
            publish(event)
        }
        return true
    }
}

@_cdecl("neiro_live_send_sysex")
public func sendLiveSysEx(_ handle: OpaquePointer?, _ port: UInt32, _ bytes: UnsafePointer<UInt8>?,
                          _ count: Int, _ time: UInt64) -> Int32 {
    guard let handle, port < 2, let bytes else { return 0 }
    return UnsafeMutablePointer<Live>(handle).pointee.submitExclusive(UInt8(port), bytes, count, time) ? 1 : 0
}
