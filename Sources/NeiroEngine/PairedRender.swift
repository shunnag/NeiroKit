// SPDX-License-Identifier: MIT
import simd

#if arch(arm64)
// Coincident parts may read the same two sample streams. Keep the
// interpolated values and, for a steady pair, its filtered output.
// A MIDI key selects a slot but can never establish a match by itself.
struct PairWindows: BitwiseCopyable {
    static let threshold = 192

    // A single hi-hat can occupy the last slot in a large voice pool.
    // Exclude the unused gap between the two ranges without scanning
    // for holes inside either range.
    @inline(__always)
    static func isDense(_ order: VoiceSlots) -> Bool {
        order.lower &+ max(0, order.limit &- order.upper) >= threshold
    }

    private static let capacity = UInt64.bitWidth
    private struct Entry: BitwiseCopyable {
        var pcmA, pcmB, bandA, bandB: UnsafePointer<Float>?
        var position = SIMD2<Double>.zero
        var stride = SIMD2<Double>.zero
    }

    struct Window {
        let samples: UnsafeMutablePointer<SIMD2<Float>>
        let bit: UInt64
        let hit: Bool
    }

    // A second stage can reuse samples after the filter and amplitude
    // envelope. A hit on the first stage already proves that both input
    // streams, positions and steps agree throughout this block.
    fileprivate struct Fixed: BitwiseCopyable {
        struct Input: BitwiseCopyable {
            var x1: UInt64 = 0, x2: UInt64 = 0, y1: UInt64 = 0, y2: UInt64 = 0
            var a1: UInt64 = 0, a2: UInt64 = 0, b0: UInt64 = 0
            var gain: UInt32 = 0, level: UInt32 = 0, delta: UInt32 = 0, multiplier: UInt32 = 0

            init() {}

            // Keep the sign of zero. Pan and sends are applied later.
            @inline(__always)
            init(_ v: borrowing Voice) {
                x1 = v.filter.x1.bitPattern
                x2 = v.filter.x2.bitPattern
                y1 = v.filter.y1.bitPattern
                y2 = v.filter.y2.bitPattern
                a1 = v.filter.a1.bitPattern
                a2 = v.filter.a2.bitPattern
                b0 = v.filter.b0.bitPattern
                gain = v.gain.bitPattern
                level = v.volume.level.bitPattern
                delta = v.volume.delta.bitPattern
                multiplier = v.volume.multiplier.bitPattern
            }

            @inline(__always)
            func matchesFilter(_ v: borrowing Voice) -> Bool {
                guard x1 == v.filter.x1.bitPattern, x2 == v.filter.x2.bitPattern,
                      y1 == v.filter.y1.bitPattern, y2 == v.filter.y2.bitPattern,
                      a1 == v.filter.a1.bitPattern, a2 == v.filter.a2.bitPattern,
                      b0 == v.filter.b0.bitPattern else { return false }
                return true
            }

            @inline(__always)
            func matchesVolume(_ v: borrowing Voice) -> Bool {
                guard gain == v.gain.bitPattern, level == v.volume.level.bitPattern,
                      delta == v.volume.delta.bitPattern, multiplier == v.volume.multiplier.bitPattern else { return false }
                return true
            }
        }

        struct End: BitwiseCopyable {
            var position = 0.0, x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            var level: Float = 0

            init() {}

            @inline(__always)
            init(_ v: borrowing Voice) {
                position = v.position
                x1 = v.filter.x1
                x2 = v.filter.x2
                y1 = v.filter.y1
                y2 = v.filter.y2
                level = v.volume.level
            }
        }

        var a = Input(), b = Input()
        var endA = End(), endB = End()
        // The same two planes hold either the finished pair or the
        // filtered samples before any per-voice level multiplications.
        var beforeVolume = false
        let samples: UnsafeMutablePointer<Float>
    }

    private let filtered: UnsafeMutablePointer<Fixed>
    fileprivate var filteredValid: UInt64 = 0

    // A slot that needed more than one volume last time is likely to
    // need it again. This only chooses which values to store on a miss.
    // Neither mask establishes a hit or keeps sample data valid.
    fileprivate var preferUnscaled: UInt64 = 0
    fileprivate var independentLevels: UInt64 = 0

    #if NEIRO_ENGINE_TESTS
    var completeHits = 0, filterHits = 0
    static var reservedBytes: Int {
        capacity * (MemoryLayout<Entry>.stride + MemoryLayout<Fixed>.stride
            + 4 * Mix.blockSize * MemoryLayout<Float>.stride)
    }
    #endif

    @inline(__always)
    fileprivate func fixed(_ window: Window) -> UnsafeMutablePointer<Fixed> {
        filtered + window.bit.trailingZeroBitCount
    }

    @inline(__always)
    fileprivate func matchingFilters(_ window: Window, _ a: borrowing Voice,
                                     _ b: borrowing Voice) -> UnsafeMutablePointer<Fixed>? {
        guard filteredValid & window.bit != 0 else { return nil }
        let saved = fixed(window)
        guard saved.pointee.a.matchesFilter(a), saved.pointee.b.matchesFilter(b) else { return nil }
        return saved
    }

    private let entries: UnsafeMutablePointer<Entry>
    private let samples: UnsafeMutablePointer<SIMD2<Float>>
    private var valid: UInt64 = 0

    init(_ storage: Storage) throws {
        let planes = try storage.buffer(repeating: Float.zero, count: 2 * Self.capacity * Mix.blockSize)
        var offset = 0
        filtered = try storage.make(Self.capacity) {
            defer { offset += 2 * Mix.blockSize }
            return Fixed(samples: planes.baseAddress! + offset)
        }
        entries = try storage.buffer(repeating: Entry(), count: Self.capacity).baseAddress!
        samples = try storage.buffer(repeating: SIMD2<Float>.zero, count: Self.capacity * Mix.blockSize).baseAddress!
    }

    // Every voice in this block renders the same number of frames.
    // Never carry samples across a block, a MIDI message or a restore.
    @inline(__always)
    mutating func beginBlock() {
        preferUnscaled = independentLevels
        independentLevels = 0
        valid = 0
        filteredValid = 0
    }

    @inline(__always)
    mutating func window(_ a: borrowing Voice, _ b: borrowing Voice,
                         _ pcmA: UnsafePointer<Float>, _ pcmB: UnsafePointer<Float>) -> Window? {
        let index = a.pitchKey & (Self.capacity - 1)
        let entry = entries + index
        let dest = samples + (index &* Mix.blockSize)
        let bit = UInt64(1) &<< index
        let position = SIMD2(a.position, b.position)
        let step = SIMD2(a.stride, b.stride)
        let bandA = a.resampler.band, bandB = b.resampler.band
        // Keep the first successful pair for each slot. When other
        // parts are detuned or entered later, avoid repeatedly writing
        // a whole window for inputs that will never be read again.
        if valid & bit != 0 {
            guard entry.pointee.pcmA == pcmA, entry.pointee.pcmB == pcmB,
                  entry.pointee.position == position, entry.pointee.stride == step,
                  entry.pointee.bandA == bandA, entry.pointee.bandB == bandB else { return nil }
            return Window(samples: dest, bit: bit, hit: true)
        }
        entry.pointee = Entry(pcmA: pcmA, pcmB: pcmB, bandA: bandA, bandB: bandB,
                              position: position, stride: step)
        return Window(samples: dest, bit: bit, hit: false)
    }

    @inline(__always)
    mutating func finish(_ window: Window) {
        valid |= window.bit
    }
}

extension Voice {
    // A pair always has two independent filters and volume envelopes. The
    // resamplers may also be able to read the same table row, or even the
    // same PCM. Check matching positions, steps and bands at entry. The
    // vibrato path also checks every input to future pitch steps.
    private struct PairInput {
        enum Layout { case separate, aligned, identical }

        var a, b: Resampler
        let pcmA, pcmB: UnsafePointer<Float>
        let originA, originB: Int

        @inline(__always)
        func layout(_ x: borrowing Voice, _ y: borrowing Voice) -> Layout {
            guard x.stride == y.stride, x.position == y.position,
                  originA == originB, a.sharesBand(with: b) else { return .separate }
            return pcmA == pcmB ? .identical : .aligned
        }

        @inline(__always)
        func sample(_ index: SIMD2<Int>, _ layout: Layout) -> SIMD2<Double> {
            let left = simd_reduce_add(a.interiorProducts(pcmA, index.x, originA))
            let right: Float
            switch layout {
            case .separate:
                right = simd_reduce_add(b.interiorProducts(pcmB, index.y, originB))
            case .aligned:
                right = simd_reduce_add(a.interiorProducts(pcmB, index.x, originA))
            case .identical:
                right = left
            }
            return SIMD2<Double>(SIMD2(left, right))
        }
    }

    @inline(__always)
    private static func writeWindow(_ a: inout Voice, _ b: inout Voice,
                                    _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                    _ frames: Int, _ rate: Double?, _ source: PairInput,
                                    _ layout: PairInput.Layout, _ samples: UnsafeMutablePointer<SIMD2<Float>>) -> Bool {
        if let rate {
            return renderMoving(&a, &b, outA, outB, frames, rate, source, layout, write: samples)
        }
        renderPair(&a, &b, outA, outB, frames, source, layout, write: samples)
        return true
    }

    // Keep this specialization out of the usual path where volume
    // matches too. Both planes are fully overwritten by the new pair.
    @inline(never)
    private static func storeUnscaledPair(_ a: inout Voice, _ b: inout Voice,
                                          _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                          _ frames: Int, _ source: PairInput,
                                          _ samples: UnsafeMutablePointer<SIMD2<Float>>,
                                          _ unscaled: UnsafeMutablePointer<Float>) {
        switch source.layout(a, b) {
        case .separate:
            renderPair(&a, &b, outA, outB, frames, source, .separate, write: samples, capture: unscaled)
        case .aligned:
            renderPair(&a, &b, outA, outB, frames, source, .aligned, write: samples, capture: unscaled)
        case .identical:
            renderPair(&a, &b, outA, outB, frames, source, .identical, write: samples, capture: unscaled)
        }
    }

    // Only prepared, fixed-pitch pairs entirely inside their sample or
    // loop qualify. A filter envelope may still change during the block.
    @inline(never)
    private static func renderWindow(_ a: inout Voice, _ b: inout Voice,
                                     _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                     _ frames: Int, _ pcmA: UnsafePointer<Float>, _ pcmB: UnsafePointer<Float>,
                                     _ windows: UnsafeMutablePointer<PairWindows>, _ window: PairWindows.Window,
                                     _ rate: Double?) -> Bool {
        let source = PairInput(a: a.resampler, b: b.resampler, pcmA: pcmA, pcmB: pcmB, originA: 15, originB: 15)
        if window.hit {
            if let rate {
                return renderMoving(&a, &b, outA, outB, frames, rate, source, .separate, read: window.samples)
            }
            if let saved = windows.pointee.matchingFilters(window, a, b) {
                // Preserve each voice's age, modulation and remaining times.
                let x = saved.pointee.endA, y = saved.pointee.endB
                let samples = saved.pointee.samples
                let level: SIMD2<Float>
                if saved.pointee.beforeVolume {
                    if !saved.pointee.a.matchesVolume(a) || !saved.pointee.b.matchesVolume(b) {
                        windows.pointee.independentLevels |= window.bit
                    }
                    #if NEIRO_ENGINE_TESTS
                    windows.pointee.filterHits += 1
                    #endif
                    level = applyVolumes(a, b, samples, outA, outB, frames)
                } else if saved.pointee.a.matchesVolume(a), saved.pointee.b.matchesVolume(b) {
                    #if NEIRO_ENGINE_TESTS
                    windows.pointee.completeHits += 1
                    #endif
                    outA.update(from: samples, count: frames)
                    outB.update(from: samples + Mix.blockSize, count: frames)
                    level = SIMD2(x.level, y.level)
                } else {
                    // The first volume mismatch regenerates this pair from
                    // interpolation, preserving the original rounding. The
                    // filter history and sample positions are unchanged.
                    renderPair(&a, &b, outA, outB, frames, source, .separate,
                               read: window.samples, capture: samples)
                    saved.pointee.beforeVolume = true
                    windows.pointee.independentLevels |= window.bit
                    return true
                }
                a.finishPair(frames, x.position, level.x, x.x1, x.x2, x.y1, x.y2)
                b.finishPair(frames, y.position, level.y, y.x1, y.x2, y.y1, y.y2)
                return true
            }
            renderPair(&a, &b, outA, outB, frames, source, .separate, read: window.samples)
            return true
        }
        // Moving filters can still share interpolation, but never the
        // filtered samples. Keep the first successful pair in each slot.
        let save = rate == nil ? windows.pointee.fixed(window) : nil
        let unscaled = windows.pointee.preferUnscaled & window.bit != 0 ? save?.pointee.samples : nil
        if let save {
            save.pointee.beforeVolume = unscaled != nil
            save.pointee.a = PairWindows.Fixed.Input(a)
            save.pointee.b = PairWindows.Fixed.Input(b)
        }
        // A filter may switch to bypass partway through a block. Only
        // expose the new data after the entire pair rendered successfully.
        if let unscaled {
            storeUnscaledPair(&a, &b, outA, outB, frames, source, window.samples, unscaled)
        } else {
            switch source.layout(a, b) {
            case .separate:
                guard writeWindow(&a, &b, outA, outB, frames, rate, source, .separate, window.samples) else { return false }
            case .aligned:
                guard writeWindow(&a, &b, outA, outB, frames, rate, source, .aligned, window.samples) else { return false }
            case .identical:
                guard writeWindow(&a, &b, outA, outB, frames, rate, source, .identical, window.samples) else { return false }
            }
        }
        if let save {
            if unscaled == nil {
                let samples = save.pointee.samples
                samples.update(from: outA, count: frames)
                (samples + Mix.blockSize).update(from: outB, count: frames)
            }
            save.pointee.endA = PairWindows.Fixed.End(a)
            save.pointee.endB = PairWindows.Fixed.End(b)
            windows.pointee.filteredValid |= window.bit
        }
        windows.pointee.finish(window)
        return true
    }

    // Keep the two Float lanes together through both multiplies. A negative
    // zero addend preserves the sign of a zero product.
    @inline(__always)
    private static func scaled(_ samples: SIMD2<Double>, _ gain: SIMD2<Float>,
                               _ level: SIMD2<Float>) -> SIMD2<Float> {
        scaled(SIMD2<Float>(samples), gain, level)
    }

    @inline(__always)
    private static func scaled(_ samples: SIMD2<Float>, _ gain: SIMD2<Float>,
                               _ level: SIMD2<Float>) -> SIMD2<Float> {
        let zero = SIMD2<Float>(repeating: -0.0)
        return simd.fma(simd.fma(samples, gain, zero), level, zero)
    }

    // Keep the same one-sample rounding margin as Resampler.span.
    // Each lane must stay in one contiguous window for the whole block.
    @inline(__always)
    private func interior(_ layer: Layer, _ frames: Int, moving: Bool = false,
                          modulateVolume: Bool = false) -> Bool {
        if (!moving && !steady) || dirtied || filter.bypass || roll.active || fadeLength != fadeFrame { return false }
        if !modulateVolume && modGain != 1 { return false }
        if volume.stage == .delay || volume.stage == .done ||
            (volume.stage != .sustain && volume.remaining < frames) { return false }
        if modulation.stage != .sustain && modulation.stage != .done && modulation.remaining < frames { return false }
        let begin = wrapped ? layer.pointee.loopBegin : 0
        let first = position - 15
        return first >= Double(begin) && first.plusProduct(Double(frames - 1), stride) + 33 <= sampleLimit(layer)
    }

    @inline(__always)
    private mutating func finishPair(_ frames: Int, _ p: Double, _ amplitude: Float,
                                     _ x1: Double, _ x2: Double, _ y1: Double, _ y2: Double,
                                     modulationLevel: Float? = nil) {
        position = p
        volume.level = amplitude
        if volume.remaining != 0 { volume.remaining -= frames }
        if let modulationLevel {
            if modulation.remaining != 0 {
                modulation.commitModulation(frames, modulationLevel)
            } else {
                // interior accepted only a sustained or finished envelope.
                // A full control period includes its first settled tick.
                // Vibrato still runs when the filter settles.
                envelopeHeld = true
                if filterEnvelopeOnly { steady = true }
            }
        } else {
            modulation.move(frames)
        }
        filter.x1 = x1
        filter.x2 = x2
        filter.y1 = y1
        filter.y2 = y2
        age &+= UInt64(frames)
    }

    @inline(__always)
    private static func applyVolumes(_ a: borrowing Voice, _ b: borrowing Voice,
                                     _ samples: UnsafePointer<Float>,
                                     _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                     _ frames: Int) -> SIMD2<Float> {
        var amp = SIMD2(a.volume.level, b.volume.level)
        let delta = SIMD2(a.volume.delta, b.volume.delta)
        let multiplier = SIMD2(a.volume.multiplier, b.volume.multiplier)
        let gain = SIMD2(a.gain, b.gain)
        typealias V = SIMD4<Float>
        let zero = V(repeating: -0.0)
        let gainA = V(repeating: gain.x), gainB = V(repeating: gain.y)

        @inline(__always)
        func write(_ i: Int, _ levelA: V, _ levelB: V) {
            let x = zero.plusProduct(V.read(samples + i), gainA)
            let y = zero.plusProduct(V.read(samples + Mix.blockSize + i), gainB)
            UnsafeMutableRawPointer(outA + i).storeBytes(of: zero.plusProduct(x, levelA), as: V.self)
            UnsafeMutableRawPointer(outB + i).storeBytes(of: zero.plusProduct(y, levelB), as: V.self)
        }

        // The recurrence is fixed for the entire span. Only skip it
        // when even the sign of a zero level will stay the same.
        var i = 0
        let next = delta.addingProduct(amp, multiplier)
        if amp.x.bitPattern == next.x.bitPattern, amp.y.bitPattern == next.y.bitPattern {
            let levelA = V(repeating: amp.x), levelB = V(repeating: amp.y)
            while i &+ 4 <= frames {
                write(i, levelA, levelB)
                i &+= 4
            }
        } else {
            // Preserve each step's rounding before scaling four adjacent
            // samples from each voice. Do not combine gain with level.
            while i &+ 4 <= frames {
                let t1 = delta.addingProduct(amp, multiplier)
                let t2 = delta.addingProduct(t1, multiplier)
                let t3 = delta.addingProduct(t2, multiplier)
                write(i, V(amp.x, t1.x, t2.x, t3.x), V(amp.y, t1.y, t2.y, t3.y))
                amp = delta.addingProduct(t3, multiplier)
                i &+= 4
            }
        }
        while i < frames {
            let input = SIMD2(samples[i], samples[Mix.blockSize + i])
            let output = scaled(input, gain, amp)
            amp = delta.addingProduct(amp, multiplier)
            outA[i] = output.x
            outB[i] = output.y
            i &+= 1
        }
        return amp
    }

    // Input is either a prepared bank or the two mapped SF2 windows
    // decoded below. Preserve sample and filter evaluation order.
    @inline(never)
    private static func processPair(_ a: inout Voice, _ b: inout Voice,
                                    _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                    _ frames: Int, _ pcmA: UnsafePointer<Float>, _ pcmB: UnsafePointer<Float>,
                                    _ originA: Int, _ originB: Int) {
        let source = PairInput(a: a.resampler, b: b.resampler, pcmA: pcmA, pcmB: pcmB,
                               originA: originA, originB: originB)
        switch source.layout(a, b) {
        case .separate: renderPair(&a, &b, outA, outB, frames, source, .separate)
        case .aligned: renderPair(&a, &b, outA, outB, frames, source, .aligned)
        case .identical: renderPair(&a, &b, outA, outB, frames, source, .identical)
        }
    }

    @inline(__always)
    private static func renderPair(_ a: inout Voice, _ b: inout Voice,
                                   _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                   _ frames: Int, _ source: PairInput, _ layout: PairInput.Layout,
                                   read: UnsafePointer<SIMD2<Float>>? = nil,
                                   write: UnsafeMutablePointer<SIMD2<Float>>? = nil,
                                   capture: UnsafeMutablePointer<Float>? = nil) {
        var x1 = SIMD2(a.filter.x1, b.filter.x1), x2 = SIMD2(a.filter.x2, b.filter.x2)
        var y1 = SIMD2(a.filter.y1, b.filter.y1), y2 = SIMD2(a.filter.y2, b.filter.y2)
        let a1 = SIMD2(a.filter.a1, b.filter.a1), a2 = SIMD2(a.filter.a2, b.filter.a2)
        let b0 = SIMD2(a.filter.b0, b.filter.b0)
        var amp = SIMD2(a.volume.level, b.volume.level)
        let delta = SIMD2(a.volume.delta, b.volume.delta)
        let multiplier = SIMD2(a.volume.multiplier, b.volume.multiplier)
        let gain = SIMD2(a.gain, b.gain)
        var p = SIMD2(a.position, b.position)
        let step = SIMD2(a.stride, b.stride)

        @inline(__always)
        func filterSample(_ samples: SIMD2<Double>, _ i: Int) {
            let input = samples.addingProduct(.init(repeating: 2), x1) + x2
            let next = (-(a1 * y1)).addingProduct(b0, input).addingProduct(-a2, y2)
            x2 = x1
            x1 = samples
            y2 = y1
            y1 = next
            if let capture {
                capture[i] = Float(next.x)
                capture[Mix.blockSize + i] = Float(next.y)
            }
            let y = scaled(next, gain, amp)
            amp = delta.addingProduct(amp, multiplier)
            outA[i] = y.x
            outB[i] = y.y
        }

        // Interpolate two frames independently of the filter recurrence.
        // Repeated addition preserves phase rounding. Both reads stay in
        // this span, which ends at or before the next MIDI event.
        var i = 0
        if read == nil && write == nil && capture == nil {
            while i &+ 2 <= frames {
                let v0 = source.sample(simd_long(p * 1024), layout)
                p += step
                let v1 = source.sample(simd_long(p * 1024), layout)
                p += step
                filterSample(v0, i)
                filterSample(v1, i &+ 1)
                i &+= 2
            }
        }
        while i < frames {
            let samples = read.map { SIMD2<Double>($0[i]) } ?? source.sample(simd_long(p * 1024), layout)
            write?[i] = SIMD2<Float>(samples)
            p += step
            filterSample(samples, i)
            i += 1
        }
        a.finishPair(frames, p.x, amp.x, x1.x, x2.x, y1.x, y2.x)
        b.finishPair(frames, p.y, amp.y, x1.y, x2.y, y1.y, y2.y)
    }

    // A new event ends the block and any envelope transition stays on
    // the single-voice path. Both voices stay untouched on failure.
    @inline(never)
    static func pair(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                     _ outB: UnsafeMutablePointer<Float>, _ frames: Int,
                     _ windows: UnsafeMutablePointer<PairWindows>? = nil) -> Bool {
        guard let la = a.region, let lb = b.region, let pcmA = la.pointee.pcm, let pcmB = lb.pointee.pcm,
              a.interior(la, frames), b.interior(lb, frames) else { return false }
        if let windows, frames <= Mix.blockSize,
           let entry = windows.pointee.window(a, b, pcmA, pcmB) {
            return renderWindow(&a, &b, outA, outB, frames, pcmA, pcmB, windows, entry, nil)
        }
        processPair(&a, &b, outA, outB, frames, pcmA, pcmB, 15, 15)
        return true
    }

    // Each lane decodes its own 16- or 24-bit window. One extra point
    // covers phase rounding, matching the bounds used by Resampler.span.
    @inline(never)
    static func pairMapped(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                           _ outB: UnsafeMutablePointer<Float>, _ frames: Int, _ bank: borrowing Bank,
                           _ scratch: UnsafeMutablePointer<Float>, movingAt rate: Double? = nil) -> Bool {
        let moving = rate != nil
        if moving && !movingReady(a, b, frames) { return false }
        guard let la = a.region, let lb = b.region, la.pointee.pcm == nil, lb.pointee.pcm == nil,
              a.interior(la, frames, moving: moving), b.interior(lb, frames, moving: moving) else { return false }
        let distances = SIMD2(a.stride, b.stride) * Double(frames - 1)
        let sizes = simd_long(distances) &+ 34
        guard sizes.x <= Resampler.scratchCount, sizes.y <= Resampler.scratchCount else { return false }
        let base = simd_long(SIMD2(a.position, b.position))
        let first = base &- 15
        let right = scratch + Resampler.scratchCount
        bank.decode(start: la.pointee.poolOffset + first.x,
                    count: min(sizes.x, la.pointee.length - first.x), into: scratch)
        bank.decode(start: lb.pointee.poolOffset + first.y,
                    count: min(sizes.y, lb.pointee.length - first.y), into: right)
        if let rate {
            return processMoving(&a, &b, outA, outB, frames, rate, UnsafePointer(scratch), UnsafePointer(right),
                                 base.x, base.y)
        }
        processPair(&a, &b, outA, outB, frames, UnsafePointer(scratch), UnsafePointer(right), base.x, base.y)
        return true
    }

    // A moving filter envelope can span several control ticks with
    // fixed pitch. Keep the state local until all ticks succeed. On
    // rejection render both scratch arrays on the single-voice path.
    @inline(never)
    static func movingPair(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                           _ outB: UnsafeMutablePointer<Float>, _ frames: Int, _ rate: Double,
                           _ windows: UnsafeMutablePointer<PairWindows>? = nil) -> Bool {
        guard movingReady(a, b, frames), let la = a.region, let lb = b.region,
              let pcmA = la.pointee.pcm, let pcmB = lb.pointee.pcm,
              a.interior(la, frames, moving: true), b.interior(lb, frames, moving: true) else { return false }
        if let windows, frames <= Mix.blockSize,
           let entry = windows.pointee.window(a, b, pcmA, pcmB) {
            return renderWindow(&a, &b, outA, outB, frames, pcmA, pcmB, windows, entry, rate)
        }
        return processMoving(&a, &b, outA, outB, frames, rate, pcmA, pcmB, 15, 15)
    }

    @inline(__always)
    private static func movingReady(_ a: borrowing Voice, _ b: borrowing Voice, _ frames: Int) -> Bool {
        guard !a.steady, !b.steady, a.filterEnvelopeOnly, b.filterEnvelopeOnly,
              (a.age ^ b.age) & 15 == 0, frames >= 16 else { return false }
        return true
    }

    @inline(never)
    private static func processMoving(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                                      _ outB: UnsafeMutablePointer<Float>, _ frames: Int, _ rate: Double,
                                      _ pcmA: UnsafePointer<Float>, _ pcmB: UnsafePointer<Float>,
                                      _ originA: Int, _ originB: Int) -> Bool {
        let source = PairInput(a: a.resampler, b: b.resampler, pcmA: pcmA, pcmB: pcmB,
                               originA: originA, originB: originB)
        switch source.layout(a, b) {
        case .separate: return renderMoving(&a, &b, outA, outB, frames, rate, source, .separate)
        case .aligned: return renderMoving(&a, &b, outA, outB, frames, rate, source, .aligned)
        case .identical: return renderMoving(&a, &b, outA, outB, frames, rate, source, .identical)
        }
    }

    // An edit, glide, pitch envelope or additional pitch source still
    // takes the regular per-voice path. A moving filter is supported.
    @inline(__always)
    private var supportsPairedVibrato: Bool {
        pitchVibrato != 0 && pitchLFO == 0 && pitchEnv == 0 && filterLFO == 0 &&
        !gsWave.active && expression == nil && age >= glideEnd && pitchSweep.end == 0
    }

    @inline(__always)
    private func sampleLimit(_ layer: Layer) -> Double {
        let loop = sampleMode == 1 || (sampleMode == 3 && !releasing)
        return Double(loop ? layer.pointee.loopEnd : layer.pointee.length)
    }

    @inline(never)
    static func vibratoPair(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                            _ outB: UnsafeMutablePointer<Float>, _ frames: Int, _ rate: Double) -> Bool {
        guard frames >= 16, (a.age ^ b.age) & 15 == 0, a.supportsPairedVibrato, b.supportsPairedVibrato,
              let la = a.region, let lb = b.region, let x = la.pointee.pcm, let y = lb.pointee.pcm,
              a.hasVolumeLFO == b.hasVolumeLFO,
              a.interior(la, frames, moving: true, modulateVolume: a.hasVolumeLFO),
              b.interior(lb, frames, moving: true, modulateVolume: b.hasVolumeLFO) else { return false }
        let source = PairInput(a: a.resampler, b: b.resampler, pcmA: x, pcmB: y, originA: 15, originB: 15)
        let limits = SIMD2(a.sampleLimit(la), b.sampleLimit(lb))
        // Identical positions at entry alone cannot guarantee that the
        // next tick will use the same resampling phase. Check every pitch
        // input. The two volume oscillators always remain independent.
        if a.age == b.age && a.cents == b.cents && a.pitchVibrato == b.pitchVibrato &&
            a.vibrato.speed == b.vibrato.speed && a.vibrato.origin == b.vibrato.origin &&
            a.vibrato.delayFrames == b.vibrato.delayFrames && la.pointee.sampleRate == lb.pointee.sampleRate &&
            source.layout(a, b) != .separate {
            if a.hasVolumeLFO {
                return renderMoving(&a, &b, outA, outB, frames, rate, source, .aligned,
                                    pitchLimits: limits, modulateVolume: true)
            }
            return renderMoving(&a, &b, outA, outB, frames, rate, source, .aligned, pitchLimits: limits)
        }
        if a.hasVolumeLFO {
            return renderMoving(&a, &b, outA, outB, frames, rate, source, .separate,
                                pitchLimits: limits, modulateVolume: true)
        }
        return renderMoving(&a, &b, outA, outB, frames, rate, source, .separate, pitchLimits: limits)
    }

    // Keep the existing fixed-pitch specializations. A pair with
    // vibrato must recheck the sample windows after every pitch step.
    @inline(__always)
    private static func renderMoving(_ a: inout Voice, _ b: inout Voice,
                                     _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                     _ frames: Int, _ rate: Double, _ input: PairInput, _ layout: PairInput.Layout,
                                     pitchLimits: SIMD2<Double>? = nil, modulateVolume: Bool = false,
                                     read: UnsafePointer<SIMD2<Float>>? = nil,
                                     write: UnsafeMutablePointer<SIMD2<Float>>? = nil) -> Bool {
        let updateFilter = pitchLimits == nil || (a.filterEnv != 0 && !a.envelopeHeld) ||
            (b.filterEnv != 0 && !b.envelopeHeld)
        var source = input
        var level = SIMD2(a.modGain, b.modGain)
        var ceiling = SIMD2(a.lfoCeiling, b.lfoCeiling)
        var control = SIMD2(a.controlMod, b.controlMod)
        var x1 = SIMD2(a.filter.x1, b.filter.x1), x2 = SIMD2(a.filter.x2, b.filter.x2)
        var y1 = SIMD2(a.filter.y1, b.filter.y1), y2 = SIMD2(a.filter.y2, b.filter.y2)
        var f1 = a.filter, f2 = b.filter
        var c1 = a.controlCutoff, c2 = b.controlCutoff
        let gain = SIMD2(a.gain, b.gain)
        var step = SIMD2(a.stride, b.stride)
        var p = SIMD2(a.position, b.position)
        var amp = SIMD4(a.volume.level, b.volume.level, a.modulation.level, b.modulation.level)
        let delta = SIMD4(a.volume.delta, b.volume.delta, a.modulation.delta, b.modulation.delta)
        let multiplier = SIMD4(a.volume.multiplier, b.volume.multiplier,
                               a.modulation.multiplier, b.modulation.multiplier)
        var i = 0
        while i < frames {
            let phase = (Int(a.age & 15) &+ i) & 15
            if phase == 0 {
                if pitchLimits != nil {
                    let at = a.age &+ UInt64(i)
                    if modulateVolume {
                        control = SIMD2(a.lfo.value(at), b.lfo.value(b.age &+ UInt64(i)))
                        (level.x, ceiling.x) = a.modulationGain(control.x)
                        (level.y, ceiling.y) = b.modulationGain(control.y)
                    }
                    let pitch = a.cents + Double(a.pitchVibrato * a.vibrato.value(at))
                    step.x = a.stepForPitch(rate, pitch)
                    if layout == .separate {
                        let other = b.cents + Double(b.pitchVibrato * b.vibrato.value(b.age &+ UInt64(i)))
                        step.y = b.stepForPitch(rate, other)
                    } else {
                        step.y = step.x
                    }
                    source.a.setStride(step.x)
                    source.b.setStride(step.y)
                }
                if updateFilter {
                    // Match the exact release height at this control tick.
                    let m1 = i > 0 && a.modulation.stage == .release
                        ? a.modulation.releaseLevel(a.modulation.remaining - i) : amp.z
                    let m2 = i > 0 && b.modulation.stage == .release
                        ? b.modulation.releaseLevel(b.modulation.remaining - i) : amp.w
                    c1 = a.cutoff.plusProduct(a.filterEnv, a.modulationValue(m1))
                    c2 = b.cutoff.plusProduct(b.filterEnv, b.modulationValue(m2))
                    f1.configure(rate, c1, a.q)
                    // Only coefficients are shared. finishPair commits each
                    // lane's own input and filter history.
                    if c1 == c2 && a.q == b.q { f2 = f1 }
                    else { f2.configure(rate, c2, b.q) }
                    if f1.bypass || f2.bypass { return false }
                }
            }
            let a1 = SIMD2(f1.a1, f2.a1), a2 = SIMD2(f1.a2, f2.a2), b0 = SIMD2(f1.b0, f2.b0)
            let end = min(frames, i + (16 - phase))
            if let pitchLimits {
                // The first position only advances. Match the one-point
                // rounding margin used by Resampler.span at the far edge.
                let last = (p - 15).addingProduct(.init(repeating: Double(end - i - 1)), step) + 33
                guard last.x <= pitchLimits.x, last.y <= pitchLimits.y else { return false }
            }
            while i < end {
                let samples = read.map { SIMD2<Double>($0[i]) } ?? source.sample(simd_long(p * 1024), layout)
                write?[i] = SIMD2<Float>(samples)
                p += step
                let input = samples.addingProduct(.init(repeating: 2), x1) + x2
                let next = (-(a1 * y1)).addingProduct(b0, input).addingProduct(-a2, y2)
                x2 = x1
                x1 = samples
                y2 = y1
                y1 = next
                let y: SIMD2<Float>
                if modulateVolume {
                    let value = scaled(next, gain, simd_min(amp.lowHalf, ceiling))
                    y = simd.fma(value, level, .init(repeating: -0.0))
                } else {
                    y = scaled(next, gain, amp.lowHalf)
                }
                amp = delta.addingProduct(amp, multiplier)
                outA[i] = y.x
                outB[i] = y.y
                i += 1
            }
        }
        if pitchLimits != nil {
            a.stride = step.x
            b.stride = step.y
            a.resampler = source.a
            b.resampler = source.b
            if modulateVolume {
                a.commitTremolo(control.x, gain: level.x, ceiling: ceiling.x)
                b.commitTremolo(control.y, gain: level.y, ceiling: ceiling.y)
            }
        }
        a.filter = f1
        b.filter = f2
        a.controlCutoff = c1
        b.controlCutoff = c2
        a.finishPair(frames, p.x, amp.x, x1.x, x2.x, y1.x, y2.x, modulationLevel: amp.z)
        b.finishPair(frames, p.y, amp.y, x1.y, x2.y, y1.y, y2.y, modulationLevel: amp.w)
        return true
    }
}
#endif
