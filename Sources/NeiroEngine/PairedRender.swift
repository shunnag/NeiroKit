// SPDX-License-Identifier: MIT
import simd

#if arch(arm64)
// Coincident parts may read the same two sample streams. Keep only the
// interpolated values, before any gain, envelope or filter. A MIDI key
// selects a slot, but never determines whether its data can be used.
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

    private let entries: UnsafeMutablePointer<Entry>
    private let samples: UnsafeMutablePointer<SIMD2<Float>>
    private var valid: UInt64 = 0

    init(_ storage: Storage) throws {
        entries = try storage.buffer(repeating: Entry(), count: Self.capacity).baseAddress!
        samples = try storage.buffer(repeating: SIMD2<Float>.zero, count: Self.capacity * Mix.blockSize).baseAddress!
    }

    // Every voice in this block renders the same number of frames.
    // Never carry samples across a block, a MIDI message or a restore.
    @inline(__always)
    mutating func beginBlock() {
        valid = 0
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
            renderPair(&a, &b, outA, outB, frames, source, .separate, read: window.samples)
            return true
        }
        // A filter may switch to bypass partway through a block. Only
        // expose the new data after the entire pair rendered successfully.
        switch source.layout(a, b) {
        case .separate:
            guard writeWindow(&a, &b, outA, outB, frames, rate, source, .separate, window.samples) else { return false }
        case .aligned:
            guard writeWindow(&a, &b, outA, outB, frames, rate, source, .aligned, window.samples) else { return false }
        case .identical:
            guard writeWindow(&a, &b, outA, outB, frames, rate, source, .identical, window.samples) else { return false }
        }
        windows.pointee.finish(window)
        return true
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
                                   write: UnsafeMutablePointer<SIMD2<Float>>? = nil) {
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
            let samples = read.map { SIMD2<Double>($0[i]) } ?? source.sample(simd_long(p * 1024), layout)
            write?[i] = SIMD2<Float>(samples)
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
