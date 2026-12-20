// SPDX-License-Identifier: MIT

// VL70-m, VL-XG mode, Mono/Poly. Releasing the top key brings the
// previous physically held key back in Mono only. One position per
// MIDI key. A link is key + 1, zero ends a chain in either direction.
// Playback state, like sounding voices, is not a preset or a snapshot.
struct VLKeys {
    private var older = MIDIValues()
    private var newer = MIDIValues()
    private var velocity = MIDIValues()
    private var last = 0

    mutating func clear() {
        if last != 0 { self = VLKeys() }
    }

    mutating func press(_ key: Int, _ input: Int) {
        if velocity[key] != 0 { _ = lift(key) }
        if last != 0 { newer[last - 1] = key + 1 }
        older[key] = last
        newer[key] = 0
        velocity[key] = input
        last = key + 1
    }

    // Return a candidate only when the most recent key is released.
    mutating func lift(_ key: Int) -> (key: Int, velocity: Int)? {
        if velocity[key] == 0 { return nil }
        let a = older[key], b = newer[key]
        velocity[key] = 0
        if a != 0 { newer[a - 1] = b }
        if b != 0 {
            older[b - 1] = a
            return nil
        }
        last = a
        if a == 0 { return nil }
        return (a - 1, velocity[a - 1])
    }
}

extension Synth {
    @inline(never)
    mutating func resumeVL(_ part: Int, _ key: Int, sounding: Bool) -> Bool {
        let held = voices.vlKeys + part
        guard var previous = held.pointee.lift(key) else { return false }
        // Do not take a slot back from a part that has stolen this voice.
        guard sounding else {
            held.pointee.clear()
            return false
        }
        let before = noteSerial
        while true {
            // Use the original input velocity. The part applies its current
            // velocity curve once. CC65 can still join the two notes here.
            noteOn(part, previous.key, previous.velocity)
            if before != noteSerial { return true }
            // The key or velocity range could have changed in the meantime.
            guard let next = held.pointee.lift(previous.key) else { return false }
            previous = next
        }
    }
}
