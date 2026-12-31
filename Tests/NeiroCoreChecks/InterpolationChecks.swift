// SPDX-License-Identifier: MIT
// Exercise the actual scalar and batched paths, including their filter callback.
private struct Counting: SampleProcessor {
    var count = 0
    mutating func process(_ sample: Float) -> Float {
        count += 1
        return sample * Float(count)
    }
}

enum InterpolationChecks {
    static func run() {
        let handle = openBank(CommandLine.arguments[1], nil, 0)!
        defer { freeBank(handle) }
        let bank = UnsafePointer<Bank>(handle).pointee
        let first = bank.presets[0].regions[0]
        precondition(first.length >= 320)
        let storage = Storage()
        defer { withExtendedLifetime(storage) {} }
        let decoded = try! storage.allocate(Float.self, count: 320)
        for i in 0..<320 { decoded[i] = bank.sample(first, i) }
        // Offset by a float to exercise unaligned vector stores. Keep a
        // guard sample on both sides of variable-length output blocks.
        let buffer = try! storage.allocate(Float.self, count: 66)
        buffer.initialize(repeating: 0, count: 66)
        let block = buffer + 1
        buffer[0] = 123
        let scratch = try! storage.allocate(Float.self, count: Resampler.scratchCount + 2) + 1
        scratch[-1] = 789
        scratch[Resampler.scratchCount] = -789
        var plain = Unfiltered()
        var filter = Resampler(Tables.shared!.kernels)
        var verified = 0, scalar = 0
        for mode in 0...2 {
            let r = try! storage.make(1) { Region() }
            r.pointee.poolOffset = mode == 2 ? 0x7fff0000 : first.poolOffset
            r.pointee.length = 128
            r.pointee.pcm = mode == 0 ? nil : UnsafePointer(decoded)
            // Straddle every rounding boundary, including phase 512.
            for half in stride(from: 1, to: 1024, by: 2) {
                let at = Double(32) + Double(half) / 1024
                for position in [at.nextDown, at, at.nextUp] {
                    for step in [0.5, 1.0, 1.71875] {
                        filter.setStride(step)
                        var cursor = position, p = position
                        precondition(filter.span(bank, r, &cursor, step, false, false, block, 13,
                                                 scratch: scratch, processor: &plain))
                        for i in 0..<13 {
                            precondition(block[i] == filter.sample(bank, r, p, false, false))
                            p += step
                            verified += 1
                        }
                        precondition(cursor == p)
                    }
                }
            }
            // Exercise the padded edge kernel with 64-frame requests,
            // including ties one ulp above or below a phase boundary.
            for base in [0, 1, r.pointee.length - 17] {
                for half in stride(from: 1, to: 1024, by: 2) {
                    let at = Double(base) + Double(half) / 1024
                    for position in [at.nextDown, at, at.nextUp] {
                        let step = 0.25
                        filter.setStride(step)
                        var cursor = position, p = position
                        precondition(filter.span(bank, r, &cursor, step, false, false, block, 64,
                                                 scratch: scratch, processor: &plain))
                        for i in 0..<64 {
                            let expected = filter.sample(bank, r, p, false, false)
                            precondition(block[i].bitPattern == expected.bitPattern,
                                         "Padded mismatch at mode \(mode), position \(position), frame \(i)")
                            p += step
                            verified += 1
                        }
                        precondition(cursor == p)
                    }
                }
            }
            for start in [0, 1, 15, 16, 36] {
                for length in [1, 2, 3, 8, 13, 15, 16, 17, 31, 32, 33, 47, 65, 92] {
                    r.pointee.loopBegin = start
                    r.pointee.loopEnd = r.pointee.loopBegin + length
                    for wrapped in [false, true] {
                        for loop in [false, true] {
                            let begin = Double(wrapped ? r.pointee.loopBegin : 0)
                            let end = Double(loop ? r.pointee.loopEnd : r.pointee.length)
                            for step in [0.001, 0.089, 0.31, 0.5, 0.999, 1.0, 1.3, 3.87, 7.1] {
                                filter.setStride(step)
                                let positions = [begin, begin + 0.9999, begin + 14.9, end - 29.1, end - 15.25, end - 0.04]
                                for position in positions where position >= begin && position < end {
                                    for count in [1, 2, 3, 4, 5, 7, 8, 13, 15, 16, 17, 19, 32, 47, 63, 64] {
                                        block[count] = 456
                                        var cursor = position, processor = Counting()
                                        let success = filter.span(bank, r, &cursor, step, loop, wrapped, block, count,
                                                                  scratch: scratch, processor: &processor)
                                        precondition(buffer[0] == 123 && block[count] == 456)
                                        if !success {
                                            precondition(cursor == position && processor.count == 0)
                                            scalar += 1
                                            continue
                                        }
                                        var p = position
                                        for i in 0..<count {
                                            precondition(p < end)
                                            let one = filter.sample(bank, r, p, loop, wrapped)
                                            precondition(one.isFinite && (one * Float(i + 1)).bitPattern == block[i].bitPattern)
                                            p += step
                                            verified += 1
                                        }
                                        precondition(cursor == p && processor.count == count)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            // Force wide interior, attack and loop windows at the largest
            // step that fits a full block, then straddle the workspace limit.
            // A failure must leave both the cursor and processor untouched.
            r.pointee.length = 320
            r.pointee.loopBegin = 16
            r.pointee.loopEnd = 300
            let capacity = Resampler.scratchCount
            let edge = Double(capacity - 34) / 63
            let front = 0.0
            let back = Double(r.pointee.loopEnd)
            for (p, loop, wrapped) in [(front, false, false), (front + 24.75, false, false),
                                       (front + 16.5, true, true), (back - 189.25, true, false)] {
                for step in [2.0, 3.0, edge.nextDown, edge, edge.nextUp, edge + 0.1, 22.0] {
                    filter.setStride(step)
                    var cursor = p, processor = Counting()
                    block[64] = 456
                    let ok = filter.span(bank, r, &cursor, step, loop, wrapped, block, 64,
                                         scratch: scratch, processor: &processor)
                    precondition(buffer[0] == 123 && block[64] == 456)
                    precondition(scratch[-1] == 789 && scratch[capacity] == -789)
                    if step <= 3 { precondition(ok) }
                    if !ok {
                        precondition(cursor == p && processor.count == 0)
                        scalar += 1
                        continue
                    }
                    var exact = p
                    for i in 0..<64 {
                        precondition(exact < Double(loop ? r.pointee.loopEnd : r.pointee.length))
                        let one = filter.sample(bank, r, exact, loop, wrapped)
                        precondition((one * Float(i + 1)).bitPattern == block[i].bitPattern)
                        exact += step
                        verified += 1
                    }
                    precondition(cursor == exact && processor.count == 64)
                }
            }
        }
        edgeGroups(bank, storage, block, scratch)
        precondition(verified > 0 && scalar > 0)
        print("Verified \(verified) samples and \(scalar) cursor-preserving fallbacks")
    }

    // At both sides of a loop every partial SIMD group must stop at
    // exactly the requested frame. Include the first wrap, a released
    // loop and the single interior center of a 32-point loop.
    private static func edgeGroups(_ original: Bank, _ storage: Storage,
                                   _ output: UnsafeMutablePointer<Float>, _ scratch: UnsafeMutablePointer<Float>) {
        var bank = original
        let high = try! storage.allocate(UInt8.self, count: 257) + 1
        let low = try! storage.allocate(UInt8.self, count: 129) + 1
        for i in 0..<256 { high[i] = UInt8(truncatingIfNeeded: i * 177 + i / 7) }
        for i in 0..<128 { low[i] = UInt8(truncatingIfNeeded: i * 103 + i / 13) }
        bank.high = UnsafeRawPointer(high)
        let pcm = try! storage.allocate(Float.self, count: 128)
        let region = try! storage.make(1) { Region() }
        region.pointee.length = 128
        region.pointee.loopBegin = 17
        var filter = Resampler(Tables.shared!.kernels), plain = Unfiltered()
        var checked = 0, scaled = 0
        for depth in [16, 24] {
            bank.low = depth == 16 ? nil : UnsafePointer(low)
            bank.decode(start: 0, count: 128, into: pcm)
            for prepared in [false, true] {
                region.pointee.pcm = prepared ? UnsafePointer(pcm) : nil
                region.pointee.loopEnd = 118
                scaled += levels(bank, region, output, scratch)
                for (loop, wrapped) in [(true, false), (true, true), (false, true)] {
                    let begin = Double(wrapped ? region.pointee.loopBegin : 0)
                    for width in [1, 7, 30, 31, 32, 33, 78] {
                        region.pointee.loopEnd = region.pointee.loopBegin + width
                        let end = Double(loop ? region.pointee.loopEnd : region.pointee.length)
                        for step in [1.0 / 128, 0.25, 1, 1.375] {
                            filter.setStride(step)
                            for n in 1...64 {
                                let length = Double(n - 1) * step
                                let starts = [begin + 1 / 1024, end - length - 1 / 1024]
                                for start in starts where start >= begin && start + length < end {
                                    output[n] = 456
                                    var p = start, cursor = start
                                    precondition(filter.span(bank, region, &cursor, step, loop, wrapped, output, n,
                                                             scratch: scratch, processor: &plain))
                                    precondition(output[-1] == 123 && output[n] == 456)
                                    precondition(scratch[-1] == 789 && scratch[Resampler.scratchCount] == -789)
                                    for i in 0..<n {
                                        let scalar = filter.sample(bank, region, p, loop, wrapped)
                                        precondition(output[i].bitPattern == scalar.bitPattern)
                                        p += step
                                        checked += 1
                                    }
                                    precondition(cursor == p)
                                }
                            }
                        }
                    }
                }
            }
        }
        print("Verified \(checked) loop-edge samples at every block length from 1 to 64")
        print("Verified \(scaled) unfiltered samples and envelope levels")
    }

    // Exercise both the interior and padded spans with a new envelope
    // state at each block boundary. The next level must agree even
    // when the current sample is masked by the ceiling or by zero gain.
    private static func levels(_ bank: borrowing Bank, _ layer: Layer, _ output: UnsafeMutablePointer<Float>,
                               _ scratch: UnsafeMutablePointer<Float>) -> Int {
        var filter = Resampler(Tables.shared!.kernels)
        var checked = 0
        let envelopes: [Envelope] = [
            .init(stage: .attack, remaining: 512, level: 0, delta: 0.017),
            .init(stage: .hold, remaining: 512, level: 1),
            .init(stage: .decay, remaining: 512, level: 1, multiplier: 0.9887),
            .init(stage: .sustain, level: 0.3),
            .init(stage: .release, remaining: 512, level: 0.265, multiplier: 0.89)
        ]
        for n in 1...64 {
            for (start, step) in [(0.0, 1.23), (17.125, 0.5), (34.999, 1.0), (69.5, 0.75)] {
                filter.setStride(step)
                for v in envelopes {
                    let gain: Float = n % 7 == 0 ? 0 : 0.813
                    let ceiling: Float = 0.673, mod: Float = 0.91
                    var processor = Unfiltered(v, gain, ceiling, mod)
                    var cursor = start, p = start, level = v.level
                    output[n] = 456
                    let ok = filter.span(bank, layer, &cursor, step, true, start != 0, output, n,
                                         scratch: scratch, processor: &processor)
                    precondition(ok)
                    for i in 0..<n {
                        let x = filter.sample(bank, layer, p, true, start != 0)
                        let expected = x * gain * min(level, ceiling) * mod
                        precondition(output[i].bitPattern == expected.bitPattern)
                        level = v.delta.plusProduct(level, v.multiplier)
                        p += step
                        checked += 1
                    }
                    precondition(cursor == p && processor.level.bitPattern == level.bitPattern)
                    precondition(output[-1] == 123 && output[n] == 456)
                    precondition(scratch[-1] == 789 && scratch[Resampler.scratchCount] == -789)
                }
            }
        }
        return checked
    }
}
