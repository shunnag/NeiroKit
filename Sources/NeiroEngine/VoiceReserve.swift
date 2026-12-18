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

    // Only called with a full pool. Count one part per occupied slot,
    // keeping the oldest release (then the oldest note) for each part.
    // The audio callback needs no additional counter updates when voices
    // start, expire, get skipped or are silenced by a reset.
    @inline(never)
    func replacement(_ slots: UnsafeMutableBufferPointer<Voice>, _ incoming: Int, _ serial: UInt64) -> Int {
        var count = SIMD32<UInt16>()
        var candidates = SIMD32<Int16>(repeating: -1)
        var parts: UInt32 = 0
        var demand = Int(limits[incoming])
        for i in slots.indices {
            let channel = slots[i].channel
            count[channel] &+= 1
            if slots[i].note == serial { continue }
            let old = Int(candidates[channel])
            if old < 0 {
                // Idle parts do not compete for the host's capacity.
                if channel != incoming { demand += Int(limits[channel]) }
                parts |= 1 << channel
            } else if slots[i].releasing != slots[old].releasing {
                if !slots[i].releasing { continue }
            } else if slots[i].note >= slots[old].note { continue }
            candidates[channel] = Int16(i)
        }
        var best = -1, bestScore = -1
        while parts != 0 {
            let channel = parts.trailingZeroBitCount
            parts &= parts &- 1
            let i = Int(candidates[channel])
            // An incoming layer may replace one on its own part if that
            // keeps the minimum. Prefer reclaiming surplus over borrowing
            // a protected slot when the host has fewer slots than promised.
            let available = count[channel] > limits[channel] ||
                (channel == incoming && count[channel] == limits[channel])
            if !available && demand <= slots.count { continue }
            let score = (available ? 32 : 0) + (slots[i].releasing ? 16 : 0) + rank(channel)
            if score > bestScore || (score == bestScore &&
                (slots[i].note < slots[best].note || (slots[i].note == slots[best].note && i < best))) {
                bestScore = score
                best = i
            }
        }
        return best
    }
}
