// SPDX-License-Identifier: MIT
import Darwin
import simd
import Synchronization

/// Immutable, shared lookup tables. A host fetches these during creation so
/// neither allocation nor the lazy initialization guard is on the audio path.
final class Tables: @unchecked Sendable {
    // Failed initialization must not poison the cache for every later
    // synth. Only host setup takes this lock, never a render or MIDI call.
    private static let cache = Mutex<Tables?>(nil)
    static var shared: Tables? {
        cache.withLock { current in
            if current == nil { current = try? Tables() }
            return current
        }
    }
    private let storage = Storage()
    let kernels: UnsafePointer<Float>
    let attenuation: UnsafePointer<Float>

    private init() throws {
        let base = try storage.allocate(Float.self, count: 32 * 513 * 32)
        for b in 0..<32 {
            let cutoff = Double(b + 1) / 32
            for p in 0...512 {
                let kernel = base + (b * 513 + p) * 32
                var total = 0.0
                for k in 0..<32 {
                    let x = Double(k - 15) - Double(p) / 512
                    let a = Double.pi * x / 16
                    let window = 0.42.plusProduct(0.5, cos(a)).plusProduct(0.08, cos(2 * a))
                    let value = x == 0 ? cutoff : sin(Double.pi * x * cutoff) / (Double.pi * x)
                    kernel[k] = Float(value * window)
                    total += Double(kernel[k])
                }
                for k in 0..<32 { kernel[k] = Float(Double(kernel[k]) / total) }
            }
        }
        kernels = UnsafePointer(base)
        let curve = try storage.allocate(Float.self, count: 128)
        for i in 0..<128 { curve[i] = abs(concave(1 - Float(i) / 127)) }
        attenuation = UnsafePointer(curve)
    }
}

@inline(__always)
func concave(_ a: Float) -> Float {
    a >= 1 ? 1 : min(1, -log10f(1 - a) * (40 / 96))
}

extension SIMD4 where Scalar == Float {
    @inline(__always)
    func plusProduct(_ a: Self, _ b: Self) -> Self {
        #if arch(arm64)
        // Keep the four lanes together even when the caller subsequently
        // reduces the result to scalar filter input.
        simd.fma(a, b, self)
        #else
        self + a * b
        #endif
    }

    @inline(__always)
    static func read(_ p: UnsafePointer<Float>) -> Self {
        UnsafeRawPointer(p).loadUnaligned(as: Self.self)
    }
}

// Passing state explicitly avoids heap boxes for a captured filter and
// amplitude. Each concrete processor is specialized in the release build.
protocol SampleProcessor {
    mutating func process(_ sample: Float) -> Float
}

// A bypassed filter still needs gain and envelope updates. Scale each
// interpolation result while it is in a register. The default processor
// keeps the original sample for the stand-alone interpolation checks.
struct Unfiltered: SampleProcessor {
    var level: Float
    let delta, multiplier, gain, ceiling, modGain: Float
    private let changing: Bool

    init(_ volume: borrowing Envelope, _ gain: Float, _ ceiling: Float, _ modGain: Float) {
        level = volume.level
        delta = volume.delta
        multiplier = volume.multiplier
        self.gain = gain
        self.ceiling = ceiling
        self.modGain = modGain
        changing = volume.remaining != 0 && (multiplier != 1 || delta != 0)
    }

    init() { self.init(Envelope(level: 1), 1, 1, 1) }

    @inline(__always)
    mutating func process(_ sample: Float) -> Float {
        let output = sample * gain * fminf(level, ceiling) * modGain
        if changing { level = delta.plusProduct(level, multiplier) }
        return output
    }
}

// A windowed-sinc interpolator. Select a narrower passband when stepping
// faster than the source to keep upper partials from folding back.
struct Resampler {
    // 63 intervals at 3 source points per frame plus 34 for the
    // interpolation window and rounding. Share one workspace per synth.
    static let scratchCount = 224

    let kernels: UnsafePointer<Float>
    private(set) var band: UnsafePointer<Float>

    init(_ kernels: UnsafePointer<Float>) {
        self.kernels = kernels
        band = kernels
    }

    @inline(__always)
    mutating func setStride(_ step: Double) {
        let index = step <= 1 ? 31 : max(1, simd_long(SIMD2(32 / step, 0)).x) &- 1
        band = kernels + index &* (513 * 32)
    }

    @inline(__always)
    func sharesBand(with other: Resampler) -> Bool { band == other.band }

    @inline(__always)
    private func products(_ samples: UnsafePointer<Float>, _ kernel: UnsafePointer<Float>) -> SIMD4<Float> {
        var sum = SIMD4<Float>.zero
        var k = 0
        while k < 32 {
            sum = sum.plusProduct(.read(kernel + k), .read(samples + k))
            k += 4
        }
        return sum
    }

    // Index in 1/1024 sample units. The last phase has its own kernel.
    // Do not carry phase 512 into the next source sample.
    @inline(__always)
    func interiorProducts(_ samples: UnsafePointer<Float>, _ index: Int, _ origin: Int) -> SIMD4<Float> {
        let phase = ((index & 1023) + 1) >> 1
        let start = (index >> 10) &- origin
        return products(samples + start, band + phase * 32)
    }

    // Preserve the exact order of the 4-lane reduction on arm64.
    @inline(__always)
    private func reduce(_ a: SIMD4<Float>, _ b: SIMD4<Float>,
                        _ c: SIMD4<Float>, _ d: SIMD4<Float>) -> SIMD4<Float> {
        let ab = SIMD4(lowHalf: a.lowHalf, highHalf: b.lowHalf) + SIMD4(lowHalf: a.highHalf, highHalf: b.highHalf)
        let cd = SIMD4(lowHalf: c.lowHalf, highHalf: d.lowHalf) + SIMD4(lowHalf: c.highHalf, highHalf: d.highHalf)
        return SIMD4(ab.x, ab.z, cd.x, cd.z) + SIMD4(ab.y, ab.w, cd.y, cd.w)
    }

    // A group stops before a wrap or envelope boundary. If the windows
    // overlap the file edges, try a padded span before falling back to ticks.
    // Failure leaves both the cursor and the filter state untouched.
    @inline(__always)
    func span<P: SampleProcessor>(_ bank: borrowing Bank, _ r: Layer, _ position: inout Double, _ step: Double,
              _ loop: Bool, _ wrapped: Bool, _ output: UnsafeMutablePointer<Float>, _ count: Int,
              scratch: UnsafeMutablePointer<Float>, processor: inout P) -> Bool {
        let begin = wrapped ? r.pointee.loopBegin : 0
        let end = loop ? r.pointee.loopEnd : r.pointee.length
        let first = position - 15
        if first < Double(begin) || first.plusProduct(Double(count &- 1), step) + 33 > Double(end) {
            guard boundarySpan(bank, r, &position, step, loop, wrapped, output, count, scratch) else { return false }
            for i in 0..<count { output[i] = processor.process(output[i]) }
            return true
        }
        // Interior positions are finite, positive SF2 point indices. Even
        // with 10 fraction bits they fit a signed 64-bit lane. simd_long
        // truncates toward zero, lowering to FCVTZS with a scale on arm64.
        let initial = simd_long(SIMD2(position, 0)).x, start = initial &- 15
        let samples: UnsafePointer<Float>
        if let pcm = r.pointee.pcm {
            samples = pcm + start
        } else {
            // Adjacent windows share almost all samples. Decode each point once.
            let points = simd_long(SIMD2(Double(count &- 1) * step, 0)).x &+ 34
            if points > Self.scratchCount { return false }
            bank.decode(start: r.pointee.poolOffset + start, count: min(points, end - start), into: scratch)
            samples = UnsafePointer(scratch)
        }
        var p = position
        @inline(__always)
        func next() -> SIMD4<Float> {
            let index = simd_long(SIMD2(p * 1024, 0)).x
            p += step
            return interiorProducts(samples, index, initial)
        }
        var i = 0
        #if arch(arm64)
        // With recursive filtering the scalar reduction feeds the
        // next output sooner. Keep the packed reduction for direct PCM.
        while P.self == Unfiltered.self && i &+ 4 <= count {
            let sum = reduce(next(), next(), next(), next())
            output[i] = processor.process(sum.x)
            output[i + 1] = processor.process(sum.y)
            output[i + 2] = processor.process(sum.z)
            output[i + 3] = processor.process(sum.w)
            i += 4
        }
        #endif
        while i < count {
            output[i] = processor.process(simd_reduce_add(next()))
            i += 1
        }
        position = p
        return true
    }

    // Keep the relatively rare edge path out of both interior
    // specializations. Validate every window before changing the cursor.
    @inline(never)
    private func boundarySpan(_ bank: borrowing Bank, _ r: Layer, _ position: inout Double,
                              _ step: Double, _ loop: Bool, _ wrapped: Bool,
                              _ output: UnsafeMutablePointer<Float>, _ count: Int,
                              _ scratch: UnsafeMutablePointer<Float>) -> Bool {
        let begin = wrapped ? r.pointee.loopBegin : 0
        let end = loop ? r.pointee.loopEnd : r.pointee.length
        guard count > 0, position >= Double(begin), position < Double(end) else { return false }
        let first = Int(position), start = first &- 15
        let estimate = position.plusProduct(Double(count &- 1), step)
        // Reject a clear crossing before replaying each phase increment.
        // The precise cursor check below decides the final sample.
        if count <= Mix.blockSize && estimate >= Double(end) + 1 { return false }
        let limit: Int
        // With at most 64 additions at 32-bit SF2 indices, cumulative
        // roundoff is less than a sample. Reserve one extra point when
        // there is room. Near a boundary use the exact scalar cursor.
        if count <= Mix.blockSize && estimate + 18 < Double(min(end, start + Self.scratchCount)) {
            limit = Int(estimate) &+ 18
        } else {
            var last = position
            for _ in 1..<count { last += step }
            guard last < Double(end) else { return false }
            limit = Int(last) &+ 17
            guard limit &- start <= Self.scratchCount else { return false }
        }
        let lower = max(start, begin), upper = min(limit, end)
        @inline(__always)
        func copy(_ index: Int, _ n: Int, _ destination: UnsafeMutablePointer<Float>) {
            if let pcm = r.pointee.pcm {
                destination.update(from: pcm + index, count: n)
            } else {
                bank.decode(start: r.pointee.poolOffset + index, count: n, into: destination)
            }
        }
        let target = scratch + (lower &- start)
        copy(lower, upper &- lower, target)
        // Most loops cover all the missing taps with one contiguous
        // range. Short loops may wrap several times on either side.
        if lower > start {
            let n = lower &- start
            if wrapped && n <= (r.pointee.loopEnd &- r.pointee.loopBegin) {
                copy(r.pointee.loopEnd &- n, n, scratch)
            } else if wrapped {
                let a = r.pointee.loopBegin, b = r.pointee.loopEnd
                var j = b
                for i in 1...(lower - start) {
                    if j == a { j = b }
                    j &-= 1
                    target[-i] = bank.sample(r.pointee, j)
                }
            } else { scratch.update(repeating: 0, count: n) }
        }
        if limit > upper {
            let n = limit &- upper
            if loop && n <= (end &- r.pointee.loopBegin) {
                copy(r.pointee.loopBegin, n, scratch + (upper &- start))
            } else if loop {
                var j = r.pointee.loopBegin
                for i in upper..<limit {
                    if j == end { j = r.pointee.loopBegin }
                    scratch[i &- start] = bank.sample(r.pointee, j)
                    j &+= 1
                }
            } else {
                (scratch + (upper &- start)).update(repeating: 0, count: n)
            }
        }
        // The interior uses four accumulators per window. A window that
        // crosses an edge uses the original scalar tap order. Interleave
        // independent windows without reassociating their products.
        typealias Window = (UnsafePointer<Float>, UnsafePointer<Float>)
        // The four lanes correspond to four output frames. A transpose
        // lets each accumulator visit the original scalar taps in order.
        @inline(__always)
        func fourTaps(_ sum: SIMD4<Float>, _ a: Window, _ b: Window, _ c: Window, _ d: Window,
                      _ k: Int) -> SIMD4<Float> {
            let s = simd_transpose(simd_float4x4(.read(a.0 + k), .read(b.0 + k),
                                               .read(c.0 + k), .read(d.0 + k))).columns
            let w = simd_transpose(simd_float4x4(.read(a.1 + k), .read(b.1 + k),
                                               .read(c.1 + k), .read(d.1 + k))).columns
            return sum.plusProduct(w.0, s.0).plusProduct(w.1, s.1)
                      .plusProduct(w.2, s.2).plusProduct(w.3, s.3)
        }
        @inline(__always)
        func window(_ p: Double) -> Window {
            // Preserve sample()'s final rounding even for the first
            // fractional sample, where adding 0.5 can round to 1.0.
            if p < 1 {
                let phase = simd_long(SIMD2(p * 512 + 0.5, 0)).x
                return (UnsafePointer(scratch), band + phase &* 32)
            }
            // At p >= 1 the low bits of the scaled cursor already
            // contain the exact rounding bit used by sample().
            let index = simd_long(SIMD2(p * 1024, 0)).x
            let c = index >> 10, phase = ((index & 1023) + 1) >> 1
            return (UnsafePointer(scratch + (c &- first)), band + phase &* 32)
        }
        let low = Double(begin + 15), high = Double(end - 16)
        var p = position, i = 0
        while i < count {
            let a = window(p)
            if p >= low && p < high {
                output[i] = simd_reduce_add(products(a.0, a.1))
            } else {
                if i &+ 2 <= count {
                    // Never mix an interior four-lane reduction into an
                    // edge group. Short loops may have no interior at all.
                    let edge = p >= high || high <= low
                    let p1 = p + step
                    if edge || p1 < low {
                        let p2 = p1 + step, p3 = p2 + step
                        let full = i &+ 4 <= count && (edge || p3 < low)
                        let third = full || (i &+ 3 <= count && (edge || p2 < low))
                        // Repeat the last valid window in any unused lanes.
                        let b = window(p1), c = third ? window(p2) : b, d = full ? window(p3) : c
                        var sum = SIMD4<Float>.zero
                        if full && i &+ 8 <= count {
                            let p4 = p3 + step, p5 = p4 + step, p6 = p5 + step, p7 = p6 + step
                            if edge || p7 < low {
                                // Interleave two independent chains. Skip
                                // only leading zeros shared by all frames.
                                let e = window(p4), f = window(p5), g = window(p6), h = window(p7)
                                var second = SIMD4<Float>.zero
                                var k = wrapped ? 0 : max(0, begin + 15 - Int(p7)) & ~3
                                while k < 32 {
                                    sum = fourTaps(sum, a, b, c, d, k)
                                    second = fourTaps(second, e, f, g, h, k)
                                    k &+= 4
                                }
                                UnsafeMutableRawPointer(output + i).storeBytes(of: sum, as: SIMD4<Float>.self)
                                UnsafeMutableRawPointer(output + i + 4).storeBytes(of: second, as: SIMD4<Float>.self)
                                i &+= 8
                                p = p7 + step
                                continue
                            }
                        }
                        let skip = wrapped ? 0 : max(0, begin + 15 - Int(full ? p3 : (third ? p2 : p1)))
                        var k = skip & ~3
                        while k < 32 {
                            sum = fourTaps(sum, a, b, c, d, k)
                            k &+= 4
                        }
                        if full {
                            UnsafeMutableRawPointer(output + i).storeBytes(of: sum, as: SIMD4<Float>.self)
                            i &+= 4
                            p = p3 + step
                        } else {
                            output[i] = sum.x
                            output[i + 1] = sum.y
                            if third { output[i + 2] = sum.z }
                            i &+= third ? 3 : 2
                            p = third ? p3 : p2
                        }
                        continue
                    }
                }
                var sum: Float = 0
                let skip = wrapped ? 0 : max(0, begin + 15 - Int(p))
                for k in skip..<32 { sum = sum.plusProduct(a.1[k], a.0[k]) }
                output[i] = sum
            }
            i &+= 1
            p += step
        }
        position = p
        return true
    }

    func sample(_ bank: borrowing Bank, _ r: Layer, _ position: Double,
                _ loop: Bool, _ wrapped: Bool) -> Float {
        let center = Int(position), first = center - 15
        let phase = Int((position - Double(center)) * 512 + 0.5)
        let weights = band + phase * 32
        let end = loop ? r.pointee.loopEnd : r.pointee.length
        if first >= (wrapped ? r.pointee.loopBegin : 0) && first + 32 <= end {
            if let pcm = r.pointee.pcm { return simd_reduce_add(products(pcm + first, weights)) }
            let offset = r.pointee.poolOffset + first
            var sum = SIMD4<Float>.zero
            var k = 0
            while k < 32 {
                let high = bank.high!.loadUnaligned(fromByteOffset: 2 * (offset + k), as: SIMD4<Int16>.self)
                var samples = SIMD4<Float>(high)
                if let low = bank.low {
                    let lo = UnsafeRawPointer(low + offset + k).loadUnaligned(as: SIMD4<UInt8>.self)
                    samples += SIMD4<Float>(lo) * (1 / 256)
                }
                sum = sum.plusProduct(.read(weights + k), samples)
                k += 4
            }
            return simd_reduce_add(sum) * (1 / 32_768)
        }

        // Until playback first wraps, preserve the attack under past taps.
        // A released mode-3 loop can wrap in the past but not the future.
        var index = first, k = 0
        var result: Float = 0
        if wrapped, index < r.pointee.loopBegin {
            let length = r.pointee.loopEnd - r.pointee.loopBegin
            index = r.pointee.loopEnd - 1 - (r.pointee.loopBegin - 1 - index) % length
            while first + k < r.pointee.loopBegin {
                result = result.plusProduct(weights[k], bank.sample(r.pointee, index))
                k += 1
                index += 1
                if index == r.pointee.loopEnd { index = r.pointee.loopBegin }
            }
        } else if index < 0 {
            k = -index
            index = 0
        }
        while k < 32 {
            let n = min(32 - k, end - index)
            for i in 0..<n { result = result.plusProduct(weights[k + i], bank.sample(r.pointee, index + i)) }
            k += n
            if !loop { break }
            index = r.pointee.loopBegin
        }
        return result
    }
}
