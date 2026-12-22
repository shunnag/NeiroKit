// SPDX-License-Identifier: MIT
import simd

// Private entry points for the Objective-C block adapter. No Objective-C
// or Core MIDI objects cross into the synthesis engine.
@_cdecl("nk_midi_words")
public func receiveWords(_ handle: OpaquePointer?, _ port: UInt32, _ group: Int32,
                         _ words: UnsafeRawPointer, _ count: UInt32, _ time: UInt64) -> UInt32 {
    receivePacket(handle, port, group, words, count, time, midi2: false)
}

@_cdecl("nk_midi2_words")
public func receiveMIDI2Words(_ handle: OpaquePointer?, _ port: UInt32, _ group: Int32,
                              _ words: UnsafeRawPointer, _ count: UInt32, _ time: UInt64) -> UInt32 {
    receivePacket(handle, port, group, words, count, time, midi2: true)
}

@inline(__always)
private func receivePacket(_ handle: OpaquePointer?, _ port: UInt32, _ group: Int32, _ words: UnsafeRawPointer,
                           _ count: UInt32, _ time: UInt64, midi2: Bool) -> UInt32 {
    // Universal MIDI Packet widths include reserved types. Continuation
    // words in a SysEx packet must never be interpreted as Note On.
    let widths = SIMD16<UInt8>(1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4)
    guard let handle, port < 2, (-1...15).contains(group) else { return 0 }
    let live = UnsafeMutablePointer<Live>(handle)
    if let n = live.pointee.submitChannelPacket(words, Int(count), time, UInt8(port), group, midi2: midi2) {
        return n
    }
    var i = 0
    var accepted: UInt32 = 0
    while i < count {
        let word = words.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
        let type = Int(word >> 28), size = Int(widths[type])
        let source = UInt8((word >> 24) & 15)
        let stream = 2 + 2 * source + UInt8(port)
        // Utility and UMP Stream packets have no group. Neither can
        // interrupt a partially received SysEx message on a MIDI port.
        let selected = type != 0 && type != 15 && (group < 0 || Int32(source) == group)
        if i + size > count {
            if selected { live.pointee.cancelFragment(time, stream) }
            break
        }
        if selected {
            let status = UInt8(truncatingIfNeeded: word >> 16)
            if type == (midi2 ? 4 : 2) {
                let value = midi2 ? words.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self) : 0
                if let event = Event.channelVoice(time, stream, word, value, midi2: midi2) {
                    if live.pointee.submit(event) { accepted &+= 1 }
                } else {
                    live.pointee.cancelFragment(time, stream)
                }
            } else if type == 3 {
                let second = words.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self)
                if live.pointee.submitFragment(time, stream, word, second) { accepted &+= 1 }
            } else if type == 1 && status >= 0xf8 {
                // Preserve interleaved SysEx7. Clocks can keep a cable
                // alive but are not counted as musical events.
                if status == 0xfe && word & 0xffff == 0 {
                    let event = Event(time: time, route: stream, status: status)
                    if live.pointee.submit(event) { accepted &+= 1 }
                } else if (status == 0xf8 || (0xfa...0xfc).contains(status)) && word & 0xffff == 0 &&
                    (time != 0 || live.pointee.sensingPorts.load(ordering: .relaxed) & (1 << port) != 0) {
                    // A queued clock can precede the arrival of an earlier
                    // timestamped FE. Check that link on the render thread.
                    _ = live.pointee.submit(Event(time: time, route: stream, status: status))
                }
            } else {
                live.pointee.cancelFragment(time, stream)
            }
        }
        i += size
    }
    return accepted
}

private extension Live {
    // One MIDIEventPacket has a single timestamp. Check it before claiming
    // tickets. Mixed UMP types, unsupported messages and full queues must
    // still follow the original parser, including its SysEx cancellation.
    @inline(__always)
    func submitChannelPacket(_ words: UnsafeRawPointer, _ count: Int, _ time: UInt64, _ port: UInt8,
                             _ group: Int32, midi2: Bool) -> UInt32? {
        let width = midi2 ? 2 : 1
        guard count >= 2 * width, count <= Self.capacity * width, count % width == 0 else { return nil }
        var i = 0, n = 0
        while i < count {
            let word = words.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            guard word >> 28 == (midi2 ? 4 : 2) else { return nil }
            let source = UInt8((word >> 24) & 15)
            if group < 0 || Int32(source) == group {
                let value = midi2 ? words.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self) : 0
                let stream = 2 + 2 * source + port
                guard Event.channelVoice(time, stream, word, value, midi2: midi2) != nil else { return nil }
                n += 1
            }
            i += width
        }
        if n == 0 { return 0 }
        let epoch = generation.load(ordering: .acquiring)
        // A failed bulk reservation must not count as an extra overrun.
        guard let first = tryReserve(UInt64(n)) else { return nil }
        // Publish the first ticket last, just like a complete SysEx. The
        // audio thread can defer this packet but never start half a chord.
        var index = n
        while i > 0 {
            i -= width
            let word = words.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            let source = UInt8((word >> 24) & 15)
            if group >= 0 && Int32(source) != group { continue }
            let value = midi2 ? words.loadUnaligned(fromByteOffset: (i + 1) * 4, as: UInt32.self) : 0
            // Validated above. The packet is borrowed for the entire call.
            var event = Event.channelVoice(time, 2 + 2 * source + port, word, value, midi2: midi2)!
            index -= 1
            event.order = first &+ UInt64(index)
            event.generation = epoch
            publish(event)
        }
        return UInt32(n)
    }
}

// One gain for the stereo pair. Instant attack and 80 ms recovery add no
// lookahead. The block owns the returned gain across render requests.
@_cdecl("nk_limit_planar")
public func limitPlanar(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                        _ count: UInt32, _ gain: Double, _ recovery: Double) -> Double {
    var i = 0, gain = gain
    let frames = Int(count)
    // At the end of exponential recovery, the next step can be smaller
    // than half an ulp. Once the state is fixed and rounds to unity in
    // Float, quiet samples need no work. Keep the exact Double for peaks.
    let stable = gain == 1 || (gain < 1 && Float(gain) == 1 && gain.plusProduct(1 - gain, recovery) == gain)
    if stable {
        let threshold = SIMD4<Float>(repeating: 0.999)
        while i + 16 <= frames {
            var safe = SIMDMask<SIMD4<Int32>>(repeating: true)
            var k = i
            while k < i + 16 {
                safe .&= simd_abs(SIMD4<Float>.read(left + k)) .< threshold
                safe .&= simd_abs(SIMD4<Float>.read(right + k)) .< threshold
                k += 4
            }
            if !all(safe) { break }
            i += 16
        }
    }
    while i < frames {
        let l = left[i], r = right[i]
        if l.isFinite && r.isFinite {
            let peak = Double(max(abs(l), abs(r)))
            gain = gain.plusProduct(1 - gain, recovery)
            if peak * gain > 0.999 { gain = 0.999 / peak }
            left[i] = l * Float(gain)
            right[i] = r * Float(gain)
        } else {
            left[i] = 0
            right[i] = 0
        }
        i += 1
    }
    return gain
}
