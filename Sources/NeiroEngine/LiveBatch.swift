// SPDX-License-Identifier: MIT
import Synchronization

// One batch is a series of complete channel voice messages. No running
// status, interleaved transport bytes or partial messages carry across calls.
@_cdecl("neiro_live_send_channels")
public func submitLiveChannels(_ handle: OpaquePointer?, _ port: UInt32, _ bytes: UnsafePointer<UInt8>?,
                               _ count: Int, _ time: UInt64) -> Int32 {
    guard let handle, port < 2, let bytes, count >= 2, count <= 3 * Live.capacity else { return 0 }

    // Reject the entire input before taking any queue space. Program Change
    // and Channel Pressure use one data byte, all other messages use two.
    var offset = 0
    var messages = 0
    while offset < count {
        let status = bytes[offset]
        guard (0x80...0xef).contains(status), offset + 1 < count, bytes[offset + 1] < 128 else { return 0 }
        if status & 0xe0 == 0xc0 { offset += 2 }
        else {
            guard offset + 2 < count, bytes[offset + 2] < 128 else { return 0 }
            offset += 3
        }
        messages += 1
    }
    guard messages <= Live.capacity else { return 0 }

    let live = UnsafeMutablePointer<Live>(handle)
    let epoch = live.pointee.generation.load(ordering: .acquiring)
    guard let ticket = live.pointee.reserve(UInt64(messages)) else { return 0 }

    // The consumer stops at the first unpublished slot. Publish that one
    // last so it sees the entire batch even if the ring wraps mid-batch.
    var first = Event()
    offset = 0
    for i in 0..<messages {
        let status = bytes[offset], short = status & 0xe0 == 0xc0
        let e = Event(time: time, order: ticket &+ UInt64(i), generation: epoch, route: UInt8(port),
                      status: status, a: bytes[offset + 1], b: short ? 0 : bytes[offset + 2])
        if i == 0 { first = e }
        else { live.pointee.publish(e) }
        offset += short ? 2 : 3
    }
    live.pointee.publish(first)
    return 1
}
