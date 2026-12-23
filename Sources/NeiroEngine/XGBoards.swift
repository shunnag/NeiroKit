// SPDX-License-Identifier: MIT

// MU128 MIDI Data Format table 1-12 and PLG100-VL pp. 6, 37, 41.
// Each board family has its own serial numbers. Support up to eight
// per family. The assigned part can listen to a different MIDI channel.
struct XGBoards: Equatable {
    static let count = 8, off = 0x7f
    private(set) var parts = SIMD8<UInt8>(repeating: UInt8(off))
    private(set) var mask: UInt32 = 0

    func capacity(_ part: Int) -> Int {
        var n = 0
        for i in 0..<Self.count where parts[i] == part { n += 1 }
        return n
    }

    static func valid(_ part: Int) -> Bool { (0..<16).contains(part) || part == off }

    mutating func assign(_ slot: Int, to part: Int) {
        parts[slot] = UInt8(part)
        mask = 0
        for i in 0..<Self.count where parts[i] != Self.off { mask |= 1 << parts[i] }
    }
}

extension Synth {
    // Without Part Assign, a mapped SG melody can play on any part.
    // After the first assignment only explicitly bound parts can play.
    // An explicit all-off is therefore distinct from the initial state.
    mutating func assignSG(_ slot: Int, _ part: Int) {
        guard slot < XGBoards.count && XGBoards.valid(part) else { return }
        var boards = sgBoards ?? XGBoards()
        boards.assign(slot, to: part)
        let lost = (sgBoards?.mask ?? UInt32.max) & ~boards.mask
        sgBoards = boards
        guard lost != 0 else { return }
        let frames = Int(rate * 0.005)
        for i in voices.indices where voices.slots[i].region != nil && voices.slots[i].sg {
            if lost & (1 << voices.slots[i].channel) != 0 {
                voices.editing(i).pointee.endSG(frames)
            }
        }
    }

    mutating func assignVL(_ slot: Int, _ part: Int) {
        guard slot < XGBoards.count && XGBoards.valid(part) else { return }
        let old = Int(vlBoards.parts[slot])
        guard old != part else { return }
        vlBoards.assign(slot, to: part)
        if old != XGBoards.off {
            voices.limitVL(old, to: vlBoards.capacity(old), rate: rate)
        }
        if part != XGBoards.off {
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
        forPart(part) { v in
            guard v.pointee.vl else { return }
            if v.pointee.releasing && v.pointee.volume.remaining <= frames { return }
            kept.include(v.pointee.note, gated: !v.pointee.releasing, capacity: capacity)
        }
        guard kept.overflow else { return }
        forPart(part) { v in
            guard v.pointee.vl else { return }
            if kept.contains(v.pointee.note) { return }
            if v.pointee.releasing && v.pointee.volume.remaining <= frames { return }
            v.pointee.pressed = false
            v.pointee.sostenuto = false
            v.pointee.volume.finish(frames)
        }
    }
}
