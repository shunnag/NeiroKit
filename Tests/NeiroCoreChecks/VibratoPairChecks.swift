// SPDX-License-Identifier: MIT
#if arch(arm64)
import Darwin

// Compare accepted pairs to one scalar tick per frame. A change of
// resampling band or a late failure must leave both voices retryable.
enum VibratoPairChecks {
    static func run() {
        let handle = openBank(CommandLine.arguments[1], nil, 0)!
        defer { freeBank(handle) }
        let bank = UnsafePointer<Bank>(handle).pointee
        check(bank, withTremolo: false)
        check(bank, withTremolo: true)
    }

    private static func check(_ bank: Bank, withTremolo: Bool) {
        let tone = bank.presets.baseAddress!
        let tables = Tables.shared!
        let storage = Storage()
        defer { withExtendedLifetime(storage) {} }
        let layers = try! storage.make(2) { tone.pointee.regions[0] }
        let output = try! GuardedPair(storage, width: 67)
        let pcm = try! storage.allocate(Float.self, count: 2048)
        for i in 0..<2048 { pcm[i] = Float(i * 4717 % 653 - 326) / 327 }
        var limited = 0, prefix = 0
        var accepted = 0, stereo = 0, changes = 0, rejected = 0, crossings = 0
        for k in 0..<8_192 {
            let rate = [8_000.0, 44_100, 48_000, 96_000, 384_000][k % 5]
            let n = (k & 63) + 1
            let aligned = k & 64 == 0
            let boundary = n == 64 && k & 128 == 0
            func make(_ lane: Int) -> Voice {
                let segment = layers + lane
                var r = tone.pointee.regions[0]
                r.pcm = UnsafePointer(pcm + 1024 * lane)
                r.length = 1024
                r.loopBegin = 11
                r.loopEnd = 1008
                r.gen[.modes] = 1
                r.gen[.vibLFODelay] = -32_768
                r.gen[.vibLFOFrequency] = Float(21 + k % 2500)
                r.gen[.vibLFOPitch] = Float(11 + k % 90)
                if withTremolo {
                    r.gen[.modLFOVolume] = lane == 1 ? -610 : 430
                    r.gen[.modLFODelay] = -32_768
                    r.gen[.modLFOFrequency] = lane == 1 ? 2607 : 1723
                }
                r.gen[.filterCutoff] = Float(7600 + (k + lane * 913) % 3000)
                r.gen[.filterQ] = 28
                r.gen[.modEnvFilter] = !boundary && k & 256 == 0 ? 600 : 0
                r.gen[.modDelay] = -32_768
                r.gen[.modAttack] = -4300
                r.gen[.modSustain] = 200
                r.gen[.modRelease] = -2900
                r.gen[.volDelay] = -32_768
                r.gen[.volAttack] = -32_768
                r.gen[.volHold] = -32_768
                r.gen[.volDecay] = -32_768
                r.gen[.volRelease] = -1600
                segment.pointee = r
                var v = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                let key = 47 + (k % 26) + (aligned ? 0 : 3 * lane)
                v.start(Channel(), tone: tone, layer: segment, part: lane, key: key, sampleKey: key,
                        velocity: 100 - lane, serial: UInt64(lane + 1), rate: rate)
                for _ in 0..<(23 + (k / 5) % 64) { _ = v.tick(bank, rate) }
                if !boundary && k & 512 != 0 {
                    v.off(Channel().xgPitch, rate)
                    _ = v.tick(bank, rate)
                }
                v.position = 55 + Double(k % 1024) / 1024
                if boundary {
                    // Eight frames fit at the original rate. The next control
                    // tick raises the pitch three octaves and crosses the loop.
                    v.age = 8
                    v.position = lane == 1 ? 896 : 55
                    v.stride = 1
                    v.resampler.setStride(1)
                    v.vibrato.speed = 1.0 / 64
                    v.vibrato.origin = 0.25
                    v.cents = log2(rate / Double(r.sampleRate)) * 1200
                    v.pitchVibrato = 3600
                } else if lane == 1 {
                    switch k >> 9 {
                    case 0: v.vibrato.origin += 0.3
                    case 1: v.pitchVibrato = -120
                    case 2: v.vibrato.delayFrames += 450
                    case 3: v.cents += 33
                    case 4: v.vibrato.speed *= 2
                    case 5: v.dirtied = true
                    case 6: v.position = 10
                    case 7: v.volume.remaining = max(1, n - 1); v.volume.stage = .release
                    case 8: v.age &+= 1
                    default: break
                    }
                }
                return v
            }
            var a = make(0), b = make(1)
            var x = a, y = b
            output.reset()
            let firstLeft = output.left[0], firstRight = output.right[0]
            let ok = Voice.vibratoPair(&a, &b, output.left, output.right, n, rate)
            output.check(n, trial: k, depth: 0)
            if boundary {
                precondition(!ok)
                crossings += 1
                if output.left[0] != firstLeft && output.right[0] != firstRight { prefix += 1 }
            }
            if ok {
                accepted += 1
                precondition((x.age ^ y.age) & 15 == 0)
                if aligned && k >> 9 > 8 { stereo += 1 }
                if x.stride != a.stride { changes += 1 }
                if a.lfoCeiling < 1 || b.lfoCeiling < 1 { limited += 1 }
                for i in 0..<n {
                    let l = x.tick(bank, rate), r = y.tick(bank, rate)
                    if l.bitPattern != output.left[i].bitPattern || r.bitPattern != output.right[i].bitPattern {
                        fatalError("Vibrato pair \(k), sample \(i) of \(n)")
                    }
                }
            } else {
                rejected += 1
            }
            // A rejected pair must be retryable, even after a late boundary.
            func verify(_ v: inout Voice, _ w: inout Voice) {
                precondition(v.steady == w.steady && v.envelopeHeld == w.envelopeHeld)
                precondition(v.age == w.age && v.position == w.position && v.stride == w.stride)
                precondition(v.modulation.remaining == w.modulation.remaining && v.volume.remaining == w.volume.remaining)
                precondition(v.modulation.level == w.modulation.level && v.volume.level == w.volume.level)
                precondition(v.modGain == w.modGain && v.lfoCeiling == w.lfoCeiling && v.controlMod == w.controlMod)
                precondition(v.resampler.sharesBand(with: w.resampler))
                precondition(v.filter.y1 == w.filter.y1 && v.filter.x2 == w.filter.x2)
                for _ in 0..<33 {
                    precondition(v.region == w.region)
                    guard v.region != nil else { break }
                    precondition(v.tick(bank, rate).bitPattern == w.tick(bank, rate).bitPattern)
                }
            }
            verify(&a, &x)
            verify(&b, &y)
        }
        if withTremolo { precondition(limited > 50) }
        precondition(prefix == crossings)
        print("Vibrato pairs \(accepted), stereo \(stereo), changing \(changes), fallbacks \(rejected), late edges \(crossings), limited \(limited)")
        precondition(accepted > 2500 && stereo > 500 && changes > 2200 && rejected > 1600 && crossings == 64)
    }
}
#endif
