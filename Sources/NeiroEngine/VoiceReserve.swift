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

    // The source priority and minimums apply per part, independently
    // of the layer's release state and note age. Higher scores leave first.
    @inline(__always)
    func priorities(_ incoming: Int, _ population: borrowing VoicePopulation) -> SIMD32<UInt8> {
        // Preserve all 16 bits of a part's count. Each half covers one
        // MIDI port. Swift can select these fixed lanes in parallel.
        let counts = population.counts
        let required = SIMD32<UInt16>(truncatingIfNeeded: limits)
        let a = SIMD16<UInt16>.zero.replacing(with: 32, where: counts.lowHalf .> required.lowHalf)
        let b = SIMD16<UInt16>.zero.replacing(with: 32, where: counts.highHalf .> required.highHalf)
        var result = SIMD32<UInt8>(truncatingIfNeeded: SIMD32(lowHalf: a, highHalf: b))
        if counts[incoming] > 0 && counts[incoming] == limits[incoming] { result[incoming] = 32 }
        if priorityGroups != 0 {
            let order = SIMD16<UInt8>(1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 10, 11, 12, 13, 14, 15)
            if priorityGroups & 1 != 0 { result.lowHalf &+= order }
            if priorityGroups & 2 != 0 { result.highHalf &+= order }
        }
        return result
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

// During a burst of Note Ons, a saturated instrument may have to
// replace many layers without rendering a frame. Cache one candidate
// per 16 slots and one per eight consecutive candidates. A replacement
// invalidates only its two entries. Both levels visit lower slots first,
// so ties still resolve exactly as in a full scan.
struct ReplacementIndex {
    private struct Choice {
        var slot = -1
        var priority = -1
        var note = UInt64.max

        @inline(__always)
        mutating func consider(_ i: Int, _ score: Int, _ serial: UInt64) {
            if score > priority || (score == priority && serial < note) {
                slot = i
                priority = score
                note = serial
            }
        }
    }

    private let best: UnsafeMutablePointer<Choice>
    private let groups: UnsafeMutablePointer<Choice>
    private var cached = false
    private var searches: UInt8 = 0
    private var ranks = SIMD32<UInt8>()

    init(_ count: Int, _ storage: Storage) throws {
        // Keep both levels in one allocation owned by the pool.
        let n = (count + 15) / 16
        best = try storage.buffer(repeating: Choice(), count: n + (n + 7) / 8).baseAddress!
        groups = best + n
    }

    // Removal and rendering can change every group. A control message,
    // release or legato transfer can affect just the visited slots.
    mutating func clear() {
        cached = false
        searches = 0
    }

    // A single stereo strike can take two slots. Use the normal
    // full scan until another layer actually needs a replacement.
    @inline(__always)
    mutating func useGroups(_ count: Int) -> Bool {
        guard count >= 128 else { return false }
        if searches == 2 { return true }
        searches &+= 1
        return false
    }

    @inline(__always)
    func invalidate(_ i: Int) {
        if cached {
            best[i >> 4].slot = -1
            groups[i >> 7].slot = -1
        }
    }

    @inline(__always)
    private func scan(_ slots: UnsafeMutableBufferPointer<Voice>, _ first: Int, _ end: Int,
                      _ scores: SIMD32<UInt8>?) -> Choice {
        var result = Choice()
        for i in first..<end {
            let rank = Int(scores?[slots[i].channel] ?? 0)
            result.consider(i, rank &+ (slots[i].releasing ? 16 : 0), slots[i].note)
        }
        return result
    }

    @inline(__always)
    private mutating func candidate(_ slots: UnsafeMutableBufferPointer<Voice>, _ scores: SIMD32<UInt8>?) -> Choice {
        let priorities = scores ?? .zero
        let refill = !cached || priorities != ranks
        if refill {
            ranks = priorities
            cached = true
        }
        var first = 0, result = Choice()
        while first < slots.count {
            let group = first >> 7
            let stop = min(first &+ 128, slots.count)
            var winner = groups[group]
            if refill || winner.slot < 0 {
                winner = Choice()
                repeat {
                    let index = first >> 4
                    let end = min(first &+ 16, stop)
                    var item = best[index]
                    if refill || item.slot < 0 {
                        item = scan(slots, first, end, scores)
                        best[index] = item
                    }
                    winner.consider(item.slot, item.priority, item.note)
                    first = end
                } while first < stop
                groups[group] = winner
            }
            result.consider(winner.slot, winner.priority, winner.note)
            first = stop
        }
        return result
    }

    @inline(never)
    mutating func oldest(_ slots: UnsafeMutableBufferPointer<Voice>) -> Int {
        let choice = candidate(slots, nil)
        invalidate(choice.slot)
        return choice.slot
    }

    @inline(never)
    mutating func reserved(_ slots: UnsafeMutableBufferPointer<Voice>, _ reserve: borrowing VoiceReserve,
                           _ part: Int, _ serial: UInt64, _ population: borrowing VoicePopulation) -> Int {
        let choice = candidate(slots, reserve.priorities(part, population))
        // Keep the cache independent of the current strike. Resolve
        // protected parts and same-strike exclusions with the full rules.
        let i = choice.priority < 32 || choice.note == serial
            ? reserve.replacement(slots, part, serial, population) : choice.slot
        if i >= 0 { invalidate(i) }
        return i
    }
}
