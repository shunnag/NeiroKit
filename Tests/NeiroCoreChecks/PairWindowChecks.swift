// SPDX-License-Identifier: MIT
#if arch(arm64)
// Exercise both fixed-pitch paths with the same cases that are compared
// against single-sample rendering. Never assume MIDI key equality implies
// that two voices can share their resampled input.
struct PairWindowChecks {
    private let windows: UnsafeMutablePointer<PairWindows>
    private let expected, actual: GuardedPair
    private let alternate: UnsafeMutablePointer<Region>
    private let pcm: UnsafeMutablePointer<Float>
    private var reused = 0, rejected = 0
    private var verifiedWidths = Set<Int>()

    init(_ storage: Storage, _ first: Region) throws {
        windows = try storage.make(1) { try PairWindows(storage) }
        expected = try GuardedPair(storage, width: 66)
        actual = try GuardedPair(storage, width: 66)
        alternate = try storage.make(1) { first }
        pcm = try storage.buffer(repeating: 0 as Float, count: 2048).baseAddress!
        for i in 0..<2048 { pcm[i] = Float((i * 719 % 991) - 495) / 501 }
    }

    private func compare(_ x: Voice, _ y: Voice) {
        precondition(x.age == y.age && x.position == y.position && x.stride == y.stride)
        precondition(x.volume.level.bitPattern == y.volume.level.bitPattern && x.volume.remaining == y.volume.remaining)
        precondition(x.modulation.level == y.modulation.level && x.modulation.remaining == y.modulation.remaining)
        precondition(x.envelopeHeld == y.envelopeHeld && x.steady == y.steady)
        precondition(x.controlCutoff == y.controlCutoff && x.filter.bypass == y.filter.bypass)
        for (a,b) in [(x.filter.a1, y.filter.a1), (x.filter.a2, y.filter.a2), (x.filter.b0, y.filter.b0),
                      (x.filter.x1, y.filter.x1), (x.filter.x2, y.filter.x2),
                      (x.filter.y1, y.filter.y1), (x.filter.y2, y.filter.y2)] {
            precondition(a.bitPattern == b.bitPattern)
        }
    }

    mutating func trial(_ first: Voice, _ second: Voice, frames: Int, movingAt rate: Double?, index: Int) {
        func run(_ a: inout Voice, _ b: inout Voice, _ out: GuardedPair, _ cache: UnsafeMutablePointer<PairWindows>?, fixed: Bool) -> Bool {
            out.reset()
            if let rate, !fixed { return Voice.movingPair(&a, &b, out.left, out.right, frames, rate, cache) }
            return Voice.pair(&a, &b, out.left, out.right, frames, cache)
        }
        func check(_ a: Voice, _ b: Voice, fixed: Bool = false) -> Bool {
            var x = a, y = b, u = a, v = b
            let ok = run(&x, &y, expected, nil, fixed: fixed)
            precondition(run(&u, &v, actual, windows, fixed: fixed) == ok)
            compare(x, u)
            compare(y, v)
            expected.check(frames, trial: index, depth: 0)
            actual.check(frames, trial: index, depth: 0)
            for i in 0..<frames {
                precondition(expected.left[i].bitPattern == actual.left[i].bitPattern &&
                             expected.right[i].bitPattern == actual.right[i].bitPattern,
                             "Shared interpolation trial \(index) at frame \(i)")
            }
            return ok
        }
        func hit(_ a: Voice, _ b: Voice) -> Bool {
            windows.pointee.window(a, b, a.region!.pointee.pcm!, b.region!.pointee.pcm!)?.hit == true
        }
        windows.pointee.beginBlock()
        guard check(first, second) else {
            // This includes moving filters that switch to bypass after
            // the first tick. No partial result can survive a fallback.
            precondition(!hit(first, second))
            rejected += 1
            return
        }
        precondition(hit(first, second))
        if rate != nil {
            // The same PCM can drive a moving and a settled filter.
            // Try both orders, including a settled pair after a moving one.
            var c = first, d = second
            c.steady = true
            d.steady = true
            c.filter.y1 += 0.25
            let count = windows.pointee.completeHits
            precondition(check(c, d, fixed: true))
            windows.pointee.beginBlock()
            precondition(check(c, d, fixed: true))
            precondition(check(first, second))
            precondition(windows.pointee.completeHits == count)
            windows.pointee.beginBlock()
            precondition(check(first, second))
        } else {
            // Both copies must still advance only their own state.
            let count = windows.pointee.completeHits
            precondition(check(first, second))
            var c = first, d = second
            c.age &+= 373
            d.age &+= 177
            c.volume.remaining = frames + 3
            d.volume.remaining = frames + 1
            c.modulation.stage = .attack
            c.modulation.remaining = frames + 17
            c.modulation.delta = 1.0 / 83
            d.modulation.stage = .decay
            d.modulation.remaining = frames + 32
            d.modulation.multiplier = 0.92
            c.left = 0.19
            d.right = 0.18
            precondition(check(c, d))
            precondition(windows.pointee.completeHits == count + 2)
            let previous = windows.pointee.filterHits
            // A one-field mismatch on either lane must stay independent.
            // In particular equal histories alone don't imply equal cutoff.
            for lane in 0..<2 {
                for field in 0..<11 {
                    var a = first, b = second
                    func perturb(_ x: inout Voice) {
                        switch field {
                        case 0: x.filter.x1 += 0.21
                        case 1: x.filter.x2 -= 0.23
                        case 2: x.filter.y1 += 0.11
                        case 3: x.filter.y2 -= 0.17
                        case 4: x.filter.a1 += 0.035
                        case 5: x.filter.a2 -= 0.019
                        case 6: x.filter.b0 += 0.13
                        case 7: x.gain += 0.1
                        case 8: x.volume.level += 0.3
                        case 9: x.volume.delta += 0.01
                        default: x.volume.multiplier *= 0.98
                        }
                    }
                    if lane == 0 { perturb(&a) } else { perturb(&b) }
                    precondition(check(a, b))
                }
            }
            precondition(check(first, second))
            precondition(windows.pointee.filterHits > previous)

            // The next block should choose unscaled storage, with the
            // same guards as a cold slot. Exercise separate sample streams,
            // aligned streams with different PCM, and identical input.
            let start = windows.pointee.filterHits
            for layout in 0..<3 {
                windows.pointee.beginBlock()
                var leader = first, partner = layout == 0 ? second : first
                if layout == 1 {
                    alternate.pointee = first.region!.pointee
                    precondition(alternate.pointee.length <= 2048)
                    alternate.pointee.pcm = UnsafePointer(pcm)
                    partner.region = UnsafePointer(alternate)
                }
                // Never carry interpolated data or a filter history over.
                leader.filter.y1 += Double(1 + layout) / 16
                partner.filter.x2 -= Double(1 + layout) / 32
                precondition(!hit(leader, partner) && check(leader, partner))
                precondition(check(leader, partner))
                var x = leader, y = partner
                x.gain = 0.731
                y.gain = 0.281
                x.volume.level = 0.817
                y.volume.level = 0.153
                x.volume.delta = 0
                y.volume.delta = 0
                x.volume.multiplier = 1
                y.volume.multiplier = 1
                precondition(check(x, y))
                // Nonconstant, dissimilar recurrences, including a tail of
                // one to three samples after the four-wide iterations.
                x.volume.stage = .decay
                y.volume.stage = .attack
                x.volume.remaining = frames + 7
                y.volume.remaining = frames
                x.volume.multiplier = 0.996
                y.volume.delta = 0.0071
                precondition(check(x, y))
                y.volume.level = -0.0
                y.volume.delta = 0
                precondition(check(x, y))
                x.volume.level = -0.0
                x.volume.delta = -0.0
                y.volume.delta = -0.0
                precondition(check(x, y))
                precondition(windows.pointee.filterHits == start + 5 * (layout + 1))
            }
            // One block with matching volumes restores complete hits on
            // the following block, including the one-frame case.
            windows.pointee.beginBlock()
            precondition(check(first, second) && check(first, second))
            precondition(windows.pointee.filterHits == start + 16)
            let complete = windows.pointee.completeHits
            windows.pointee.beginBlock()
            precondition(check(first, second) && check(first, second))
            precondition(windows.pointee.completeHits == complete + 1)
            verifiedWidths.insert(frames)
            // +0 and -0 gains must not be treated as a complete match.
            windows.pointee.beginBlock()
            var u = first, v = second
            u.gain = 0
            v.volume.level = 0
            precondition(check(u, v) && check(u, v) && check(u, v))
            let before = windows.pointee.completeHits
            u.gain = -0.0
            precondition(check(u, v))
            precondition(windows.pointee.completeHits == before)
            u.gain = 0
            v.volume.level = -0.0
            precondition(check(u, v))
            windows.pointee.beginBlock()
            precondition(check(first, second))
            precondition(windows.pointee.completeHits == before)
            // Check agreement on the following block as well. Use the
            // same slot, with a changed history even for a one-frame run.
            windows.pointee.beginBlock()
            u = first
            v = second
            u.filter.x1 = 0
            precondition(check(u, v))
            u.filter.x1 = -0.0
            precondition(check(u, v))
            precondition(windows.pointee.completeHits == before)
            windows.pointee.beginBlock()
            precondition(check(first, second))
        }
        var a = first, b = second
        // A hit still has to apply independent gain, amplitude and history.
        a.gain *= 0.23
        b.volume.level *= 0.75
        a.filter.x1 += 0.125
        b.filter.y2 -= 0.25
        precondition(check(a, b))
        reused += 2 * frames
        // A collision in the same slot must leave an exact result. Change
        // each metadata field in isolation, alternating the affected lane.
        func change(_ v: inout Voice) {
            switch (index >> 1) & 3 {
            case 0: v.position += 1.0 / 512
            case 1: v.stride += 1.0 / 64
            case 2:
                let original = v.resampler
                v.resampler.setStride(2.5)
                if original.sharesBand(with: v.resampler) { v.resampler.setStride(1) }
            default:
                alternate.pointee = v.region!.pointee
                precondition(alternate.pointee.length <= 2048)
                alternate.pointee.pcm = UnsafePointer(pcm)
                v.region = UnsafePointer(alternate)
            }
        }
        if index & 1 == 0 { change(&a) } else { change(&b) }
        _ = check(a, b)
        precondition(!hit(a, b) && hit(first, second))
        precondition(check(first, second))
        windows.pointee.beginBlock()
        precondition(!hit(first, second))
    }

    func verify() {
        func enabled(_ front: Int, _ back: Int) -> Bool {
            let slots = VoiceSlots(lower: front, upper: 1024 - back, limit: back == 0 ? front : 1024)
            return PairWindows.isDense(slots)
        }
        let n = PairWindows.threshold
        precondition(!enabled(0, 1) && !enabled(32, 1))
        precondition(!enabled(n - 2, 1) && !enabled(n - 1, 0))
        precondition(enabled(n - 1, 1) && enabled(n, 0) && enabled(0, n))
        precondition(enabled(1000, 24))
        precondition(reused > 8_000 && rejected > 10)
        if windows.pointee.completeHits > 0 {
            precondition(windows.pointee.filterHits > 1000)
            precondition(verifiedWidths == Set(1...64))
            print("Verified unscaled pairs across \(verifiedWidths.count) widths and three sample layouts")
            print("Shared \(windows.pointee.completeHits) complete and \(windows.pointee.filterHits) filtered pairs, \(PairWindows.reservedBytes) bytes")
        }
        print("Verified \(reused) samples from repeated pairs and \(rejected) fallbacks")
    }
}
#endif
