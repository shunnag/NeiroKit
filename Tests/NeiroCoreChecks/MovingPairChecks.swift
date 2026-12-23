// SPDX-License-Identifier: MIT
#if arch(arm64)
enum MovingPairChecks {
    static func run(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        for depth in [0, 16, 24] { check(bank, tone, storage, depth) }
    }

    private static func check(_ original: Bank, _ tone: Tone, _ storage: Storage, _ depth: Int) {
        var bank = original
        let tables = Tables.shared!
        let capacity = 2 * Resampler.scratchCount
        let scratch = try! storage.allocate(Float.self, count: capacity + 2) + 1
        scratch[-1] = 21
        scratch[capacity] = -21
        if depth != 0 {
            let high = try! storage.allocate(UInt8.self, count: 8193) + 1
            let low = try! storage.allocate(UInt8.self, count: 4097) + 1
            for i in 0..<8192 { high[i] = UInt8(truncatingIfNeeded: i * 47 + i / 7) }
            for i in 0..<4096 { low[i] = UInt8(truncatingIfNeeded: i * 23 + i / 3) }
            bank.high = UnsafeRawPointer(high)
            bank.low = depth == 16 ? nil : UnsafePointer(low)
        }
        let layers = try! storage.make(2) { tone.pointee.regions[0] }
        let pcm = try! storage.allocate(Float.self, count: 4096)
        let output = try! GuardedPair(storage, width: 66)
        var repeated = try! PairWindowChecks(storage, tone.pointee.regions[0])
        let left = output.left, right = output.right
        for i in 0..<4096 { pcm[i] = Float((i * 541 % 1013) - 500) / 540 }
        var accepted = 0, rejected = 0, shared = 0
        for k in 0..<4096 {
            let rate: Double = [8_000, 44_100, 48_000, 96_000][(k >> 4) & 3]
            let n = k % 64 + 1
            func make(_ lane: Int) -> Voice {
                let base = k + (k & 256 == 0 ? 0 : lane * 289)
                let layer = layers + lane
                var r = tone.pointee.regions[0]
                r.poolOffset = depth == 0 ? (base & 4 == 0 ? 16 : 0x7fff_0000) : lane * 2048
                r.length = 2048
                r.loopBegin = 16
                r.loopEnd = 1920
                r.pcm = depth == 0 ? UnsafePointer(pcm + lane * 2048) : nil
                r.gen[.modes] = 1
                r.gen[.filterQ] = base & 128 == 0 ? 0 : Float(5 + base % 891)
                r.gen[.filterCutoff] = Float(6_200 + base % 7000)
                r.gen[.modEnvFilter] = base & 1 == 0 ? 8_500 : -6_100
                r.gen[.volDelay] = -32768
                r.gen[.volAttack] = -32768
                r.gen[.volHold] = -32768
                r.gen[.volDecay] = -3600
                r.gen[.volSustain] = 320
                r.gen[.volRelease] = -3000
                r.gen[.modDelay] = -32768
                r.gen[.modAttack] = base & 2 == 0 ? -5400 : -32768
                r.gen[.modHold] = -32768
                r.gen[.modDecay] = -2300
                r.gen[.modSustain] = 918
                r.gen[.modRelease] = -3000
                layer.pointee = r
                var x = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                let key = 48 + base % 32
                x.start(Channel(), tone: tone, layer: layer, part: lane, key: key, sampleKey: key,
                        velocity: 115, serial: UInt64(lane + 1), rate: rate)
                let stagger = k % 11 == 1 ? lane : 0
                for _ in 0..<(53 + k % 117 + stagger) { _ = x.tick(bank, rate) }
                x.position = Double(75) + Double((k + 211 * lane) % 1024) / 1024
                if k & 1024 != 0 { x.off(Channel().xgPitch, rate) }
                if lane == 1 {
                    switch k % 13 {
                    case 1: x.volume.remaining = n - 1
                    case 2: x.modulation.remaining = n - 1
                    case 3: x.dirtied = true
                    case 4: x.position = Double(r.loopEnd) - 8
                    default: break
                    }
                }
                return x
            }
            var a = make(0), b = make(1)
            if depth == 0 {
                repeated.trial(a, b, frames: n, movingAt: rate, index: k)
            }
            var x = a, y = b
            output.reset()
            let ok = depth == 0
                ? Voice.movingPair(&a, &b, left, right, n, rate)
                : Voice.pairMapped(&a, &b, left, right, n, bank, scratch, movingAt: rate)
            precondition(scratch[-1] == 21 && scratch[capacity] == -21)
            if ok {
                for i in 0..<n {
                    if x.age & 15 == 0 { x.dirtied = true }
                    if y.age & 15 == 0 { y.dirtied = true }
                    let u = x.tick(bank, rate), v = y.tick(bank, rate)
                    precondition(u.bitPattern == left[i].bitPattern && v.bitPattern == right[i].bitPattern,
                                 "Filter pair \(k) frame \(i)")
                    accepted += 2
                }
                if a.controlCutoff == b.controlCutoff && a.q == b.q { shared += 1 }
            } else {
                rejected += 1
            }
            output.check(n, trial: k, depth: depth)
            func equal(_ x: Voice, _ y: Voice) {
                precondition(x.age == y.age && x.position == y.position && x.stride == y.stride)
                precondition(x.volume.level == y.volume.level && x.volume.remaining == y.volume.remaining)
                precondition(x.modulation.level == y.modulation.level && x.modulation.remaining == y.modulation.remaining)
                precondition(x.controlCutoff == y.controlCutoff && x.filter.a1 == y.filter.a1 && x.filter.a2 == y.filter.a2)
                precondition(x.filter.x1 == y.filter.x1 && x.filter.x2 == y.filter.x2)
                precondition(x.filter.y1 == y.filter.y1 && x.filter.y2 == y.filter.y2)
            }
            equal(a, x)
            equal(b, y)
        }
        if depth == 0 { repeated.verify() }
        print("Verified \(accepted) samples with moving filters at depth \(depth), \(shared) shared updates, \(rejected) fallbacks")
        precondition(accepted > 50_000 && shared > 200 && rejected > 600)
    }
}
#endif
