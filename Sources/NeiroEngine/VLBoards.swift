// SPDX-License-Identifier: MIT

// PLG100-VL pp. 6, 37, 41. A serial number identifies a board, not a
// channel or a SoundFont layer. Allow up to eight explicit assignments,
// as in Poly-VL sequences. A part without one keeps ordinary SF2 playback.
struct VLBoards: Equatable {
    static let count = 8, off = 0x7f
    private(set) var parts = SIMD8<UInt8>(repeating: UInt8(off))
    private(set) var mask: UInt32 = 0

    func capacity(_ part: Int) -> Int {
        var n = 0
        for i in 0..<Self.count where parts[i] == part { n += 1 }
        return n
    }

    static func valid(_ part: Int) -> Bool { part < 16 || part == off }

    mutating func assign(_ slot: Int, to part: Int) {
        parts[slot] = UInt8(part)
        mask = 0
        for i in 0..<Self.count where parts[i] != Self.off { mask |= 1 << parts[i] }
    }
}

extension Synth {
    mutating func assignVL(_ slot: Int, _ part: Int) {
        guard slot < VLBoards.count && VLBoards.valid(part) else { return }
        let old = Int(vlBoards.parts[slot])
        guard old != part else { return }
        vlBoards.assign(slot, to: part)
        if old != VLBoards.off {
            voices.limitVL(old, to: vlBoards.capacity(old), rate: rate)
        }
        if part != VLBoards.off {
            voices.limitVL(part, to: vlBoards.capacity(part), rate: rate)
        }
    }
}

// Count a layered note once, even if some of its layers have already
// started to release. The held notes outrank tails, then latest wins.
// This small set lives on the stack, including at full polyphony.
private struct VLStrikes {
    private var notes = SIMD8<UInt64>()
    private var held: UInt8 = 0
    private var count = 0
    private(set) var overflow = false

    mutating func include(_ note: UInt64, gated: Bool, capacity: Int) {
        guard capacity > 0 else { overflow = true; return }
        var oldest = 0
        for i in 0..<count {
            if notes[i] == note {
                if gated { held |= 1 << i }
                return
            }
            let a = held & (1 << i) != 0
            let b = held & (1 << oldest) != 0
            if a != b ? !a : notes[i] < notes[oldest] { oldest = i }
        }
        if count == capacity {
            overflow = true
            let wasHeld = held & (1 << oldest) != 0
            if gated != wasHeld ? !gated : note < notes[oldest] { return }
        } else {
            oldest = count
            count += 1
        }
        notes[oldest] = note
        if gated { held |= 1 << oldest } else { held &= ~(1 << oldest) }
    }

    func contains(_ note: UInt64) -> Bool {
        for i in 0..<count where notes[i] == note { return true }
        return false
    }
}

extension VoicePool {
    @inline(never)
    func limitVL(_ part: Int, to capacity: Int, rate: Double) {
        if capacity == 0 { vlKeys[part].clear() }
        var kept = VLStrikes()
        let frames = Int(rate * 0.005)
        for i in 0..<limit {
            let v = slots.baseAddress! + i
            guard v.pointee.region != nil && v.pointee.channel == part && v.pointee.vl else { continue }
            if v.pointee.releasing && v.pointee.volume.remaining <= frames { continue }
            kept.include(v.pointee.note, gated: !v.pointee.releasing, capacity: capacity)
        }
        guard kept.overflow else { return }
        for i in 0..<limit {
            let v = slots.baseAddress! + i
            guard v.pointee.region != nil && v.pointee.channel == part && v.pointee.vl else { continue }
            if kept.contains(v.pointee.note) { continue }
            if v.pointee.releasing && v.pointee.volume.remaining <= frames { continue }
            v.pointee.pressed = false
            v.pointee.sostenuto = false
            v.pointee.volume.finish(frames)
        }
    }
}
