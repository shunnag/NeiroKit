// SPDX-License-Identifier: MIT

// MIDI Active Sensing is a property of the link, separate from a
// song's patches or controller values. The audio timeline is the only
// clock, including when a caller advances without producing audio.
struct ActiveSensing {
    private(set) var elapsed = SIMD2<Int32>(repeating: -1)
    var disconnected: UInt8 = 0
    var enabled: Bool { elapsed.x >= 0 || elapsed.y >= 0 }

    @inline(__always)
    mutating func receive(_ port: Int, _ status: UInt8) {
        if status == 0xfe || elapsed[port] >= 0 { elapsed[port] = 0 }
    }

    mutating func stop(_ port: Int) {
        elapsed[port] = -1
        disconnected |= 1 << port
    }

    mutating func move(_ frames: Int) {
        // Only armed timers advance, bounded by the receiver's interval.
        if elapsed.x >= 0 { elapsed.x += Int32(frames) }
        if elapsed.y >= 0 { elapsed.y += Int32(frames) }
    }
}

extension Synth {
    // An event exactly at the boundary can still renew the link.
    // When there is none, silence begins on that frame. Use the
    // current module mode, even following an in-stream GS Reset.
    mutating func linkSpan(_ frames: Int) -> Int {
        var count = frames
        for port in 0..<2 where sensing.elapsed[port] >= 0 {
            let gs = Profile.isGS(modules[dual ? port : 0].profile)
            let interval = Int((rate * (gs ? 0.420 : 0.300)).rounded(.up))
            let left = interval - Int(sensing.elapsed[port])
            if left > 0 { count = min(count, left) }
            else { disconnect(port) }
        }
        sensing.move(count)
        return count
    }

    // All Sounds Off, All Notes Off and Reset All Controllers for
    // the disconnected input. A part can listen to a different port
    // than its default, and more than one part can listen to a channel.
    private mutating func disconnect(_ port: Int) {
        sensing.stop(port)
        streams[port].reset()
        var targets: UInt32 = 0
        for i in 0..<16 { targets |= receivers[16 * port + i] }
        if targets == 0 { return }
        var buses = 0
        let slots = voices.slots
        for i in 0..<voices.limit where slots[i].region != nil {
            let part = slots[i].channel
            if targets & (1 << part) != 0 { slots[i].region = nil }
            else { buses |= 1 << bus(part) }
        }
        voices.trim()
        var reset = 0
        while targets != 0 {
            let part = targets.trailingZeroBitCount
            targets &= targets &- 1
            reset |= 1 << bus(part)
            voices.vlKeys[part].clear()
            resetControllers(part)
        }
        for b in 0..<2 where reset & ~buses & (1 << b) != 0 {
            modules[b].effects.clear()
        }
    }
}
