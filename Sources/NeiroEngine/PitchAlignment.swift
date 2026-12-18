// SPDX-License-Identifier: MIT

// Two Hann windows half a cycle apart can cancel at every overlap.
// Reposition only the inaudible head as it wraps. Both slopes retain
// the requested pitch ratio. The dry path never enters this delay.
struct PitchAlignment {
    private(set) var first = 0.0, second = 0.0

    // The search can reach 64 steps of about 0.5 ms, including at 8 kHz.
    static func tail(_ rate: Double) -> Double { rate * 0.04 }

    @inline(__always)
    mutating func update(_ head: Phase, _ width: Double, _ pre: Double,
                         _ rate: Double, _ history: PitchHistory, enabled: Bool = true) {
        let high: UInt64 = 1 << 63
        let current = head.position
        if ((current &- head.increment) ^ current) & high == 0 { return }
        let rising = head.increment & high != 0
        let a = (current & high != 0) == rising
        let ref = pre + width * 0.5 + (a ? second : first)
        let start = rising ? pre + width : pre
        let extra = enabled ? history.match(ref, start, rate) : 0
        if a { first = extra } else { second = extra }
    }
}

// Borrow the current delay line. 'available' is the largest valid
// integer delay, including delay zero (the input just written).
struct PitchHistory {
    let samples: UnsafeMutableBufferPointer<SIMD2<Float>>
    let position: Int
    let available: Int
    let channel: Int

    @inline(never)
    func match(_ reference: Double, _ nominal: Double, _ rate: Double) -> Double {
        let ref = Int(reference.rounded()), start = Int(nominal.rounded())
        let fraction = (reference - Double(ref)) - (nominal - Double(start))
        let step = Int((rate * 0.0005).rounded())
        let limit = step * 64
        // Stagger the second set of samples by half a step. A steady
        // tone at a multiple of 1 kHz can otherwise vanish on this grid.
        let split = 12 * step + step / 2
        if max(ref, start + limit) + split + 11 * step > available { return 0 }
        let n = samples.count
        let data = samples.baseAddress!
        @inline(__always)
        func read(_ delay: Int) -> Float {
            let i = position &- delay
            return data[i < 0 ? i &+ n : i][channel]
        }

        // Two 12-sample reference blocks and two overlapping grids.
        // The largest grid index is 63 + 11. All storage is fixed size.
        return withUnsafeTemporaryAllocation(of: Float.self, capacity: 176) { storage in
            let a = storage.baseAddress!, b = a + 12
            let u = b + 12, v = u + 76
            var refEnergy: Float = 1e-28
            for i in 0..<12 {
                let delay = ref &+ (i &* step)
                a[i] = read(delay)
                b[i] = read(delay &+ split)
                refEnergy.addProduct(a[i], a[i])
                refEnergy.addProduct(b[i], b[i])
            }
            if refEnergy == 1e-28 { return 0 }
            for i in 0..<75 {
                let delay = start &+ (i &* step)
                u[i] = read(delay)
                v[i] = read(delay &+ split)
            }

            // Compare four offsets at a time by normalized correlation.
            // Reserve the endpoint for the nominal unshifted window.
            // A peak on an edge cannot be refined on both sides.
            var chosen = 0
            var best: Float = -2, baseline: Float = -2
            var x = 0
            while x < 64 {
                var xy = SIMD4<Float>.zero, power = SIMD4<Float>(repeating: refEnergy)
                for i in 0..<12 {
                    let l = UnsafeRawPointer(u + (x &+ i)).loadUnaligned(as: SIMD4<Float>.self)
                    let r = UnsafeRawPointer(v + (x &+ i)).loadUnaligned(as: SIMD4<Float>.self)
                    xy.addProduct(l, SIMD4(repeating: a[i]))
                    xy.addProduct(r, SIMD4(repeating: b[i]))
                    power.addProduct(l, l)
                    power.addProduct(r, r)
                }
                let score = (2 * xy) / power
                if x == 0 { baseline = score.x }
                for lane in 0..<4 where x + lane != 0 && score[lane] > best {
                    best = score[lane]
                    chosen = (x + lane) * step
                }
                x += 4
            }
            @inline(__always)
            func score(_ offset: Int) -> Float {
                var xy: Float = 0, power = refEnergy
                for i in 0..<12 {
                    let delay = start &+ offset &+ (i &* step)
                    let l = read(delay), r = read(delay &+ split)
                    xy.addProduct(a[i], l)
                    xy.addProduct(b[i], r)
                    power.addProduct(l, l)
                    power.addProduct(r, r)
                }
                return 2 * xy / power
            }

            // Halve the step to one sample, then fit a parabola to the
            // three neighboring values. Leave uncorrelated attacks alone.
            var gap = step
            while gap > 1 {
                gap = (gap + 1) / 2
                let low = max(1, chosen - gap), high = min(limit - 1, chosen + gap)
                let l = score(low), h = score(high)
                if l > best { best = l; chosen = low }
                if h > best { best = h; chosen = high }
            }
            if best < 0.5 || (best < 0.95 && best < baseline + 0.01) { return 0 }
            let l = score(chosen - 1), r = score(chosen + 1)
            let q = 2 * best - l - r
            let delta = q > 1e-8 ? max(-0.5, min(0.5, (r - l) * 0.5 / q)) : 0
            return max(0, Double(chosen) + Double(delta) + fraction)
        }
    }
}
