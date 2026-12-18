// SPDX-License-Identifier: MIT

// Per-part minimums are promises at saturation, not preallocated slots.
// A region consumes one slot. A host may choose a pool larger or smaller
// than the source module. Both the limits and priorities are fixed-size.
struct VoiceReserve {
    var limits = SIMD32<UInt8>()
    private var defaults = SIMD32<UInt8>()
    private var priorityGroups: UInt8 = 0
    private(set) var total = 0
    var edited: Bool { limits != defaults }
    var active: Bool { total != 0 || priorityGroups != 0 }

    // The MU100 starts with two elements except A10 and B10. An SC-55
    // has 24 partials in each independent group, in GS block order.
    mutating func reset(_ profile: Int, _ start: Int, _ end: Int) {
        for part in start..<end {
            let index = part & 15
            let count: UInt8 = switch profile {
            case Profile.xg: index == 9 ? 0 : 2
            case Profile.sc55: index == 0 ? 6 : (index < 10 ? 2 : 0)
            default: 0
            }
            if index == 0 {
                let group: UInt8 = 1 << (part >> 4)
                if profile == Profile.sc55 { priorityGroups |= group }
                else { priorityGroups &= ~group }
            }
            total += Int(count) - Int(limits[part])
            defaults[part] = count
            limits[part] = count
        }
    }

    @discardableResult
    mutating func setXG(_ part: Int, _ value: Int) -> Bool {
        let sum = total - Int(limits[part]) + value
        guard value <= 64, sum <= 64 else { return false }
        limits[part] = UInt8(value)
        total = sum
        return true
    }

    mutating func setGS(_ port: Int, _ data: Payload) {
        guard data.count == 16 else { return }
        var sum = 0
        for i in 0..<16 { sum += data[i] }
        if sum > 24 { return }
        for i in 0..<16 {
            let part = port * 16 + blockPart(i)
            total += data[i] - Int(limits[part])
            limits[part] = UInt8(data[i])
        }
    }

    // The codec has already validated each byte. Reconstruct the count
    // and check the module's aggregate limit before committing any state.
    mutating func validate(_ first: Int, _ second: Int, _ dual: Bool) -> Bool {
        total = 0
        for port in 0..<2 {
            let profile = port == 0 || !dual ? first : second
            var sum = 0
            for i in 0..<16 { sum += Int(limits[port * 16 + i]) }
            switch profile {
            case Profile.sc55, Profile.auto: if sum > 24 { return false }
            case Profile.xg: if dual { return false }
            default: if sum != 0 { return false }
            }
            total += sum
        }
        return total <= 64
    }

    @inline(__always)
    private func rank(_ part: Int) -> Int {
        if priorityGroups & (1 << (part >> 4)) == 0 { return 0 }
        let index = part & 15
        return index == 9 ? 0 : (index < 9 ? index + 1 : index)
    }

    // Prefer a surplus slot even if it belongs to a higher-priority
    // part. If all slots are protected, borrowing is allowed only for
    // hosts with less capacity than the active and incoming minimums.
    @inline(never)
    func replacement(_ slots: UnsafeMutableBufferPointer<Voice>, _ incoming: Int, _ serial: UInt64,
                     _ population: borrowing VoicePopulation) -> Int {
        var best = -1, bestScore = -1
        var oldest = UInt64.max
        for i in slots.indices {
            let note = slots[i].note
            if note == serial { continue }
            let channel = slots[i].channel
            let count = population.counts[channel]
            let available = count > limits[channel] ||
                (channel == incoming && count == limits[channel])
            let score = (available ? 32 : 0) + (slots[i].releasing ? 16 : 0) + rank(channel)
            if score > bestScore || (score == bestScore && note < oldest) {
                oldest = note
                bestScore = score
                best = i
            }
        }
        if bestScore >= 32 { return best }
        var demand = 0
        var parts = population.parts | (1 << incoming)
        while parts != 0 {
            demand += Int(limits[parts.trailingZeroBitCount])
            parts &= parts &- 1
        }
        return demand > slots.count ? best : -1
    }
}

// Built only when a saturated instrument first needs a replacement.
// For a series of simultaneous keys, only transfers to another part
// change the counts. Rendering and all operations that can leave holes
// call VoicePool.trim() before the next Note On.
struct VoicePopulation {
    var counts = SIMD32<UInt16>()
    var parts: UInt32 = 0

    mutating func collect(_ slots: UnsafeMutableBufferPointer<Voice>) {
        counts = .zero
        let first = slots[0].channel
        var end = 1
        while end < slots.count && slots[end].channel == first { end += 1 }
        parts = 1 << first
        counts[first] = UInt16(end)
        for i in end..<slots.count {
            let p = slots[i].channel
            parts |= 1 << p
            counts[p] &+= 1
        }
    }

    mutating func move(_ from: Int, _ to: Int) {
        if from == to { return }
        counts[from] &-= 1
        if counts[from] == 0 { parts &= ~(1 << from) }
        counts[to] &+= 1
        parts |= 1 << to
    }
}
