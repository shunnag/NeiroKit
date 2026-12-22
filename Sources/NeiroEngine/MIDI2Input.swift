// SPDX-License-Identifier: MIT

// MIDI Association M2-104-UM, sections 2.1.3, 7.4 and Appendix D.2.
// Each channel message takes one event. Preserve the first CC in its
// usual fields and fit the remaining data in the slot's SysEx storage.
// No other input can interleave these messages, even at a ring wrap.
extension Event {
    // The leading CC is always 0, 99 or 101. None is a continuous
    // controller, so the renderer flushes earlier edits before dispatch.
    static func sequence(_ time: UInt64, _ stream: UInt8, _ channel: UInt8, _ selector: UInt8,
                         _ msb: UInt8, _ lsb: UInt8, _ high: UInt8, _ low: UInt8 = 0) -> Event {
        let data = (UInt32(lsb) << 16) | (UInt32(high) << 8) | UInt32(low)
        // Bank 0, program 0 and RPN value 0 still require expansion.
        return Event(time: time, route: stream, status: 0xb0 | channel, a: selector, b: msb,
                     trailing: 0x0100_0000 | data)
    }

    @inline(__always)
    func finishSequence(fixed: Bool, _ send: (UInt8, UInt8, UInt8) -> Void) {
        let lsb = UInt8((trailing >> 16) & 127)
        let high = UInt8((trailing >> 8) & 127)
        if a == 0 {
            send(status, 32, lsb)
            if !fixed { send(0xc0 | (status & 15), high, 0) }
        } else {
            send(status, a - 1, lsb)
            send(status, 6, high)
            send(status, 38, UInt8(trailing & 127))
        }
    }

    @inline(__always)
    static func channelVoice(_ time: UInt64, _ stream: UInt8, _ word: UInt32, _ value: UInt32,
                             midi2: Bool) -> Event? {
        let status = UInt8(truncatingIfNeeded: word >> 16)
        if !midi2 {
            let a = UInt8(truncatingIfNeeded: word >> 8), b = UInt8(truncatingIfNeeded: word)
            guard (0x80...0xef).contains(status), a < 128, b < 128 else { return nil }
            return Event(time: time, route: stream, status: status, a: a, b: b)
        }
        let channel = status & 15
        let index = UInt8((word >> 8) & 127)
        let high = UInt8(value >> 25)
        let low = UInt8((value >> 18) & 127)
        func message(_ command: UInt8, _ a: UInt8, _ b: UInt8 = 0) -> Event {
            Event(time: time, route: stream, status: command | channel, a: a, b: b)
        }
        switch status & 0xf0 {
        case 0x20, 0x30:
            let select: UInt8 = status < 0x30 ? 101 : 99
            return .sequence(time, stream, channel, select, index, UInt8(word & 127), high, low)
        case 0x80, 0xa0:
            return message(status, index, high)
        case 0x90:
            // Velocity zero is a real Note On in MIDI 2.0.
            return message(status, index, max(1, high))
        case 0xb0:
            // Bank select and data entry have dedicated packet formats.
            switch index {
            case 0, 6, 32, 38, 98...101: break
            default: return message(status, index, high)
            }
        case 0xc0:
            let program = UInt8((value >> 24) & 127)
            if word & 1 == 0 { return message(status, program) }
            return .sequence(time, stream, channel, 0, UInt8((value >> 8) & 127), UInt8(value & 127), program)
        case 0xd0:
            return message(status, high)
        case 0xe0:
            return message(status, low, high)
        default: break
        }
        return nil
    }
}
