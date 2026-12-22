// SPDX-License-Identifier: MIT
import simd

#if arch(arm64)
extension Voice {
    // A pair always has two independent filters and volume envelopes. The
    // resamplers may also be able to read the same table row, or even the
    // same PCM. The test is exact and applies only to this constant-step span.
    private struct PairInput {
        enum Layout { case separate, aligned, identical }

        let a, b: Resampler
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

    // Keep the two Float lanes together through both multiplies. A negative
    // zero addend preserves the sign of a zero product.
    @inline(__always)
    private static func scaled(_ samples: SIMD2<Double>, _ gain: SIMD2<Float>,
                               _ level: SIMD2<Float>) -> SIMD2<Float> {
        let zero = SIMD2<Float>(repeating: -0.0)
        return simd.fma(simd.fma(SIMD2<Float>(samples), gain, zero), level, zero)
    }

    // Keep the same one-sample rounding margin as Resampler.span.
    // Each lane must stay in one contiguous window for the whole block.
    @inline(__always)
    private func interior(_ layer: Layer, _ frames: Int, moving: Bool = false) -> Bool {
        if (!moving && !steady) || dirtied || filter.bypass || roll.active || fadeLength != fadeFrame { return false }
        if modGain != 1 { return false }
        if volume.stage == .delay || volume.stage == .done ||
            (volume.stage != .sustain && volume.remaining < frames) { return false }
        if modulation.stage != .sustain && modulation.stage != .done && modulation.remaining < frames { return false }
        let loop = sampleMode == 1 || (sampleMode == 3 && !releasing)
        let begin = wrapped ? layer.pointee.loopBegin : 0
        let end = loop ? layer.pointee.loopEnd : layer.pointee.length
        let first = position - 15
        return first >= Double(begin) && first.plusProduct(Double(frames - 1), stride) + 33 <= Double(end)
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
                envelopeHeld = true
                steady = true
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
                                   _ frames: Int, _ source: PairInput, _ layout: PairInput.Layout) {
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
        for i in 0..<frames {
            let samples = source.sample(simd_long(p * 1024), layout)
            p += step
            let input = samples.addingProduct(.init(repeating: 2), x1) + x2
            let next = (-(a1 * y1)).addingProduct(b0, input).addingProduct(-a2, y2)
            x2 = x1
            x1 = samples
            y2 = y1
            y1 = next
            let y = scaled(next, gain, amp)
            amp = delta.addingProduct(amp, multiplier)
            outA[i] = y.x
            outB[i] = y.y
        }
        a.finishPair(frames, p.x, amp.x, x1.x, x2.x, y1.x, y2.x)
        b.finishPair(frames, p.y, amp.y, x1.y, x2.y, y1.y, y2.y)
    }

    // A new event ends the block and any envelope transition stays on
    // the single-voice path. Both voices stay untouched on failure.
    @inline(never)
    static func pair(_ a: inout Voice, _ b: inout Voice, _ outA: UnsafeMutablePointer<Float>,
                     _ outB: UnsafeMutablePointer<Float>, _ frames: Int) -> Bool {
        guard let la = a.region, let lb = b.region, let pcmA = la.pointee.pcm, let pcmB = lb.pointee.pcm,
              a.interior(la, frames), b.interior(lb, frames) else { return false }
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
                           _ outB: UnsafeMutablePointer<Float>, _ frames: Int, _ rate: Double) -> Bool {
        guard movingReady(a, b, frames), let la = a.region, let lb = b.region,
              let pcmA = la.pointee.pcm, let pcmB = lb.pointee.pcm,
              a.interior(la, frames, moving: true), b.interior(lb, frames, moving: true) else { return false }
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

    @inline(__always)
    private static func renderMoving(_ a: inout Voice, _ b: inout Voice,
                                     _ outA: UnsafeMutablePointer<Float>, _ outB: UnsafeMutablePointer<Float>,
                                     _ frames: Int, _ rate: Double, _ source: PairInput, _ layout: PairInput.Layout) -> Bool {
        var x1 = SIMD2(a.filter.x1, b.filter.x1), x2 = SIMD2(a.filter.x2, b.filter.x2)
        var y1 = SIMD2(a.filter.y1, b.filter.y1), y2 = SIMD2(a.filter.y2, b.filter.y2)
        var f1 = a.filter, f2 = b.filter
        var c1 = a.controlCutoff, c2 = b.controlCutoff
        let gain = SIMD2(a.gain, b.gain), step = SIMD2(a.stride, b.stride)
        var p = SIMD2(a.position, b.position)
        var amp = SIMD4(a.volume.level, b.volume.level, a.modulation.level, b.modulation.level)
        let delta = SIMD4(a.volume.delta, b.volume.delta, a.modulation.delta, b.modulation.delta)
        let multiplier = SIMD4(a.volume.multiplier, b.volume.multiplier,
                               a.modulation.multiplier, b.modulation.multiplier)
        var i = 0
        while i < frames {
            let phase = (Int(a.age & 15) &+ i) & 15
            if phase == 0 {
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
            let a1 = SIMD2(f1.a1, f2.a1), a2 = SIMD2(f1.a2, f2.a2), b0 = SIMD2(f1.b0, f2.b0)
            let end = min(frames, i + (16 - phase))
            while i < end {
                let samples = source.sample(simd_long(p * 1024), layout)
                p += step
                let input = samples.addingProduct(.init(repeating: 2), x1) + x2
                let next = (-(a1 * y1)).addingProduct(b0, input).addingProduct(-a2, y2)
                x2 = x1
                x1 = samples
                y2 = y1
                y1 = next
                let y = scaled(next, gain, amp.lowHalf)
                amp = delta.addingProduct(amp, multiplier)
                outA[i] = y.x
                outB[i] = y.y
                i += 1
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
