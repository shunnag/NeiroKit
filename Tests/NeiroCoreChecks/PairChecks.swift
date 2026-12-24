// SPDX-License-Identifier: MIT
#if arch(arm64)
// Keep writes to the sentinels separate from the optimized render loop.
// Check every unused slot in both lanes, including each leading guard.
struct GuardedPair {
    private let base: UnsafeMutablePointer<Float>
    private let width: Int
    var left: UnsafeMutablePointer<Float> { base + 1 }
    var right: UnsafeMutablePointer<Float> { base + (width + 1) }

    init(_ storage: Storage, width: Int) throws {
        precondition(width >= 66)
        self.width = width
        base = try storage.allocate(Float.self, count: 2 * width)
        base.initialize(repeating: .nan, count: 2 * width)
    }

    @inline(never)
    func reset() {
        for i in 0..<(2 * width) { base[i] = Float(512 + i) }
    }

    @inline(never)
    func check(_ frames: Int, trial: Int, depth: Int) {
        precondition((0...64).contains(frames))
        for lane in [0, width] {
            for i in 0..<width where i == 0 || i > frames {
                let offset = lane + i
                if base[offset] != Float(512 + offset) {
                    fatalError("Output guard \(offset) changed in trial \(trial), depth \(depth), frames \(frames)")
                }
            }
        }
    }
}

enum PairChecks {
    static func run() {
        let handle = openBank(CommandLine.arguments[1], nil, 0)!
        defer { freeBank(handle) }
        let bank = UnsafePointer<Bank>(handle).pointee
        for depth in [0, 16, 24] { check(bank, depth) }
    }

    private static func check(_ original: Bank, _ depth: Int) {
        var bank = original
        let tone = bank.presets.baseAddress!
        let first = tone.pointee.regions[0]
        let tables = Tables.shared!
        let storage = Storage()
        defer { withExtendedLifetime(storage) {} }
        let la = try! storage.make(2) { first }
        let lb = la + 1
        let output = try! GuardedPair(storage, width: 67)
        let split = try! GuardedPair(storage, width: 67)
        var splitLengths = Set<Int>()
        var repeated = try! PairWindowChecks(storage, tone.pointee.regions[0])
        let left = output.left, right = output.right
        let decoded = try! storage.allocate(Float.self, count: 700)
        for i in 0..<700 { decoded[i] = Float((i * 2671 % 811) - 405) / 405 }
        // Both SF2 chunks may be unaligned. Give each lane different
        // content and keep guards on either side of the two workspaces.
        let high = try! storage.allocate(UInt8.self, count: 1_401) + 1
        let low = try! storage.allocate(UInt8.self, count: 701) + 1
        if depth != 0 {
            for i in 0..<1_400 { high[i] = UInt8(truncatingIfNeeded: i * 79 + i / 11) }
            for i in 0..<700 { low[i] = UInt8(truncatingIfNeeded: i * 47 + 1) }
            bank.high = UnsafeRawPointer(high)
            bank.low = depth == 16 ? nil : UnsafePointer(low)
        }
        let capacity = 2 * Resampler.scratchCount
        let scratch = try! storage.allocate(Float.self, count: capacity + 2) + 1
        scratch[-1] = 29
        scratch[capacity] = -29
        var passed = 0, rejected = 0, tooWide = 0
        for k in 0..<8_192 {
            let frames = 1 + k % 64, rate = [8_000.0, 44_100, 48_000, 96_000][(k >> 6) & 3]
            let edge = depth != 0 && (k >> 8) & 15 == 15 && frames == 64
            let wider = edge && k & 64 != 0
            func make(_ lane: Int, _ layer: UnsafeMutablePointer<Region>) -> Voice {
                let n = k + lane * 907
                var r = first
                r.poolOffset = depth == 0 ? (n & 512 == 0 ? 220 : 0x7fff0000) : 12 + 331 * lane
                r.length = 320
                r.loopBegin = 12
                r.loopEnd = 270
                r.pcm = depth == 0 ? UnsafePointer(decoded + 331 * lane) : nil
                r.gen[.modes] = 1
                r.gen[.filterCutoff] = Float(5400 + n % 6300)
                r.gen[.filterQ] = Float(n % 301 + 5)
                r.gen[.volDelay] = -32768
                r.gen[.volAttack] = -32768
                r.gen[.volHold] = -32768
                r.gen[.volDecay] = -32768
                r.gen[.volSustain] = Float((n % 11) * 16)
                r.gen[.volRelease] = -2400
                r.gen[.modDelay] = -32768
                r.gen[.modAttack] = -32768
                r.gen[.modHold] = -32768
                r.gen[.modDecay] = -32768
                layer.pointee = r
                var v = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                let key = 38 + n % 40
                v.start(Channel(), tone: tone, layer: layer, part: lane, key: key,
                        sampleKey: key, velocity: 51 + n % 74, serial: UInt64(lane + 1), rate: rate)
                for _ in 0..<(4 + n % 17) { _ = v.tick(bank, rate) }
                if n & 2 == 0 { v.off(Channel().xgPitch, rate) }
                if v.dirtied { _ = v.tick(bank, rate) }
                let origin = 49.0
                v.position = origin + Double(n & 1023) / 1024
                v.stride = [0.026, 0.5, 1, 1.71875, 1.3, 3, 0.383333, 1.00012][(n >> 3) & 7]
                if edge {
                    let points = Resampler.scratchCount - 34 + ((wider && lane == (k >> 7) & 1) ? 1 : 0)
                    v.stride = (Double(points) + 0.25) / 63
                }
                v.resampler.setStride(v.stride)
                if lane == 1 {
                    switch (k >> 8) & 15 {
                    case 1: v.dirtied = true
                    case 2: v.position = Double(r.loopEnd) - 1
                    case 3: v.position = Double(0) + 10
                    case 4: v.steady = false
                    case 5: v.fadeLength = 12
                    case 6: v.volume.stage = .release; v.volume.remaining = frames - 1
                    case 7: v.filter.bypass = true
                    default: break
                    }
                }
                return v
            }
            var a = make(0, la), b = make(1, lb)
            if depth == 0 {
                repeated.trial(a, b, frames: frames, movingAt: nil, index: k)
            }
            // A silent gain must retain the sign of the scaled sample.
            if k & 1024 != 0 { b.gain = -0.0 }
            let originalA = a, originalB = b
            var x = a, y = b
            output.reset()
            let success = depth == 0
                ? Voice.pair(&a, &b, left, right, frames)
                : Voice.pairMapped(&a, &b, left, right, frames, bank, scratch)
            precondition(scratch[-1] == 29 && scratch[capacity] == -29)
            if wider {
                precondition(!success)
                tooWide += 1
            }
            if success {
                precondition((k >> 8) & 15 == 0 || (k >> 8) & 15 >= 8)
                for i in 0..<frames {
                    let l = x.tick(bank, rate), r = y.tick(bank, rate)
                    precondition(l.bitPattern == left[i].bitPattern && r.bitPattern == right[i].bitPattern,
                                 "Pair at \(k), depth \(depth), frame \(i)")
                    passed += 2
                }
            } else {
                rejected += 1
            }
            output.check(success ? frames : 0, trial: k, depth: depth)
            func compare(_ v: Voice, _ reference: Voice) {
                precondition(v.position.bitPattern == reference.position.bitPattern && v.age == reference.age)
                precondition(v.volume.level.bitPattern == reference.volume.level.bitPattern &&
                             v.volume.remaining == reference.volume.remaining)
                precondition(v.modulation.level.bitPattern == reference.modulation.level.bitPattern &&
                             v.modulation.remaining == reference.modulation.remaining)
                let f = v.filter, g = reference.filter
                for (p, q) in [(f.x1, g.x1), (f.x2, g.x2), (f.y1, g.y1), (f.y2, g.y2),
                               (f.a1, g.a1), (f.a2, g.a2), (f.b0, g.b0)] {
                    precondition(p.bitPattern == q.bitPattern)
                }
            }
            compare(a, x)
            compare(b, y)

            // An event may stop the loop at any frame. Splitting a valid
            // span there must leave both voices ready for the next call.
            if success && frames > 1 && !edge {
                var u = originalA, v = originalB
                let cut = 1 + (k / 64) % min(frames - 1, 15)
                split.reset()
                for (start, length) in [(0, cut), (cut, frames - cut)] {
                    let l = split.left + start, r = split.right + start
                    let ok = depth == 0
                        ? Voice.pair(&u, &v, l, r, length)
                        : Voice.pairMapped(&u, &v, l, r, length, bank, scratch)
                    precondition(ok, "Split at \(cut) of \(frames), depth \(depth), trial \(k)")
                    split.check(start + length, trial: k, depth: depth)
                    precondition(scratch[-1] == 29 && scratch[capacity] == -29)
                }
                splitLengths.insert(cut)
                for i in 0..<frames {
                    precondition(left[i].bitPattern == split.left[i].bitPattern &&
                                 right[i].bitPattern == split.right[i].bitPattern)
                }
                compare(u, x)
                compare(v, y)
            }
        }
        precondition(splitLengths == Set(1...15))
        let input = depth == 0 ? "prepared" : "\(depth)-bit"
        if depth == 0 { repeated.verify() }
        print("Verified \(passed) paired voice samples and \(rejected) fallbacks (\(input))")
        precondition(passed > 190_000 && rejected >= 3_584)
        precondition(depth == 0 || tooWide == 4)
    }
}
#endif
