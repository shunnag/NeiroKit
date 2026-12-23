// SPDX-License-Identifier: MIT
#if arch(arm64)
// A filter envelope can reach sustain or zero between two control ticks.
// The new cutoff belongs to the next tick, even in a 16-frame block.
enum SettledPairChecks {
    static func run(_ original: Bank, _ tone: Tone, _ storage: Storage) {
        let tables = Tables.shared!
        let capacity = 2 * Resampler.scratchCount
        let scratch = try! storage.allocate(Float.self, count: capacity + 2) + 1
        scratch[-1] = -38
        scratch[capacity] = 38
        let high = try! storage.allocate(UInt8.self, count: 8193) + 1
        let low = try! storage.allocate(UInt8.self, count: 4097) + 1
        let pcm = try! storage.allocate(Float.self, count: 4096)
        for i in 0..<8192 { high[i] = UInt8(truncatingIfNeeded: i * 29 + i / 47) }
        for i in 0..<4096 {
            low[i] = UInt8(truncatingIfNeeded: i * 43 + i / 13)
            pcm[i] = Float((i * 587 % 619) - 309) / 314
        }
        let layers = try! storage.make(2) { tone.pointee.regions[0] }
        let output = try! GuardedPair(storage, width: 66)
        var repeated = try! PairWindowChecks(storage, tone.pointee.regions[0])
        var checked = 0, rejected = 0
        for (depth, samePCM) in [(0, false), (0, true), (16, false), (24, false)] {
            var bank = original
            if depth != 0 {
                bank.high = UnsafeRawPointer(high)
                bank.low = depth == 16 ? nil : UnsafePointer(low)
            }
            for k in 0..<(10 * 128) {
                let phase = k & 15
                let rate: Double = k & 16 == 0 ? 48_000 : 96_000
                let kind = k >> 7
                let n = kind == 9 ? 15 : [16, 17, 31, 64][(k >> 5) & 3]
                func make(_ lane: Int) -> Voice {
                    let layer = layers + lane
                    var r = tone.pointee.regions[0]
                    let offset = samePCM ? 0 : lane * 2048
                    r.poolOffset = offset
                    r.length = 2048
                    r.loopBegin = 12
                    r.loopEnd = 1932
                    r.pcm = depth == 0 ? UnsafePointer(pcm + offset) : nil
                    r.gen[.modes] = 1
                    // A shared sample must still pass through independent filters and gains.
                    r.gen[.filterQ] = samePCM && phase & 1 == 0 && lane == 1 ? 100 : 60
                    r.gen[.filterCutoff] = 8000
                    r.gen[.modEnvFilter] = -1400
                    r.gen[.volDelay] = -32768
                    r.gen[.volAttack] = -32768
                    r.gen[.volHold] = -32768
                    r.gen[.volDecay] = 0
                    r.gen[.volSustain] = 280
                    r.gen[.volRelease] = -1200
                    r.gen[.modDelay] = -32768
                    r.gen[.modAttack] = -32768
                    r.gen[.modHold] = -32768
                    r.gen[.modDecay] = 0
                    r.gen[.modSustain] = 710
                    r.gen[.modRelease] = -1200
                    layer.pointee = r
                    var v = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                    v.start(Channel(), tone: tone, layer: layer, part: lane, key: 61, sampleKey: 61,
                            velocity: 111, serial: UInt64(lane + 1), rate: rate)
                    for _ in 0..<(48 + phase) { _ = v.tick(bank, rate) }
                    precondition(!v.steady && v.filterEnvelopeOnly && !v.filter.bypass)
                    v.position = 77 + Double((k * 233) & 1023) / 1024
                    if kind == 4 && lane == 1 { v.position += 1.0 / 1024 }
                    if kind == 5 && lane == 0 {
                        v.stride *= 1.02
                        v.resampler.setStride(v.stride)
                    }
                    if kind == 1 || kind == 3 || kind == 7 { v.off(Channel().xgPitch, rate) }
                    if !(kind == 2 && lane == 1 || kind == 3 && lane == 0) {
                        // Place the envelope just beyond a transition. Keep the old
                        // coefficients and history until the control clock advances.
                        v.modulation.remaining = 0
                        v.modulation.advance()
                        precondition(v.modulation.stage == .sustain || v.modulation.stage == .done)
                    }
                    if lane == 1 {
                        if samePCM { v.gain *= 0.5 }
                        if kind == 8 { v.modGain = 0.75 }
                        if kind == 6 { v.modulation.stage = .decay; v.modulation.remaining = n - 1 }
                        if kind == 7 { v.q = 0; v.cutoff = 13_500 }
                    }
                    return v
                }
                var a = make(0), b = make(1)
                if depth == 0 {
                    repeated.trial(a, b, frames: n, movingAt: rate, index: k)
                }
                var x = a, y = b
                output.reset()
                let ok = depth == 0
                    ? Voice.movingPair(&a, &b, output.left, output.right, n, rate)
                    : Voice.pairMapped(&a, &b, output.left, output.right, n, bank, scratch, movingAt: rate)
                precondition(ok == (kind < 6), "Settled pair \(k) at depth \(depth)")
                func checkSamples() {
                    for i in 0..<n {
                        let l = x.tick(bank, rate), r = y.tick(bank, rate)
                        precondition(l.bitPattern == output.left[i].bitPattern && r.bitPattern == output.right[i].bitPattern)
                    }
                    checked += n * 2
                    output.check(n, trial: k, depth: depth)
                    precondition(scratch[-1] == -38 && scratch[capacity] == 38)
                }
                if ok {
                    checkSamples()
                    if x.steady && y.steady {
                        // Continue through the steady path without resetting either lane.
                        output.reset()
                        let continued = depth == 0
                            ? Voice.pair(&a, &b, output.left, output.right, n)
                            : Voice.pairMapped(&a, &b, output.left, output.right, n, bank, scratch)
                        precondition(continued)
                        checkSamples()
                    }
                } else {
                    rejected += 1
                    output.check(n, trial: k, depth: depth)
                    precondition(scratch[-1] == -38 && scratch[capacity] == 38)
                }
                func compare(_ a: inout Voice, _ b: inout Voice) {
                    precondition(a.steady == b.steady && a.envelopeHeld == b.envelopeHeld)
                    precondition(a.controlCutoff == b.controlCutoff && a.filter.bypass == b.filter.bypass)
                    precondition(a.age == b.age && a.position == b.position)
                    precondition(a.volume.level == b.volume.level && a.volume.remaining == b.volume.remaining)
                    precondition(a.modulation.level == b.modulation.level && a.modulation.remaining == b.modulation.remaining)
                    precondition(a.filter.b0 == b.filter.b0 && a.filter.a1 == b.filter.a1 && a.filter.a2 == b.filter.a2)
                    precondition(a.filter.x1 == b.filter.x1 && a.filter.x2 == b.filter.x2)
                    precondition(a.filter.y1 == b.filter.y1 && a.filter.y2 == b.filter.y2)
                    for i in 0..<34 {
                        if i == 9 {
                            a.off(Channel().xgPitch, rate)
                            b.off(Channel().xgPitch, rate)
                        }
                        precondition(a.tick(bank, rate).bitPattern == b.tick(bank, rate).bitPattern)
                    }
                }
                compare(&a, &x)
                compare(&b, &y)
            }
        }
        precondition(checked == 327680 && rejected == 2048)
        repeated.verify()
        print("Verified \(checked) paired samples across settled filter ticks and \(rejected) fallbacks")
    }
}
#endif
