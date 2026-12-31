// SPDX-License-Identifier: MIT
import Darwin

private extension Envelope {
    @inline(__always)
    func limit(_ n: Int) -> Int { stage == .sustain || stage == .done ? n : min(n, remaining) }
}

// Advance both envelopes in the recursive filter loop. Their levels
// have independent slopes and the caller stops at either stage boundary.
private struct Filtered: SampleProcessor {
    var filter: Filter
    var amplitude: SIMD2<Float>
    let multiplier, delta: SIMD2<Float>
    let gain, modGain, ceiling: Float

    @inline(__always)
    mutating func process(_ x: Float) -> Float {
        let output = filter.processActive(x) * gain * fminf(amplitude.x, ceiling) * modGain
        #if arch(arm64)
        amplitude = delta.addingProduct(amplitude, multiplier)
        #else
        amplitude = delta + amplitude * multiplier
        #endif
        return output
    }
}

extension Voice {
    @inline(__always)
    private var loops: Bool {
        sampleMode == 1 || (sampleMode == 3 && !releasing)
    }

    // Stop at the common sample start, a control tick or a wrap. A zero
    // result delegates that frame to tick(), including one-shot endings.
    // Use the same additions as the resampler even when no PCM is read.
    @inline(__always)
    private mutating func silentSpan(_ layer: Layer, _ count: Int) -> Int {
        if volume.stage == .delay && age < UInt64(sampleLead) {
            return min(count, Int(sampleLead) - Int(age))
        }
        if dirtied || (!steady && age & 15 == 0) { return 0 }
        let end = Double(loops ? layer.pointee.loopEnd : layer.pointee.length)
        var moved = 0
        while moved < count && position < end {
            position += stride
            moved += 1
        }
        return moved
    }

    // A seek and a sounding frame advance the same sample clock. Keep
    // the routing metadata out of this per-frame path. Only the audible
    // branch needs a reference to the sample pool.
    @inline(__always)
    private mutating func advanceClock(_ rate: Double, audible: Bool) -> Float? {
        let amplitude = volume.next()
        if volume.stage == .done { region = nil; return nil }
        let env = modulation.next()
        let delayed = volume.stage == .delay
        if delayed && age < UInt64(sampleLead) { age &+= 1; return nil }
        if dirtied || age & 15 == 0 { control(rate, env, audible: audible) }
        else if audible && fadeLength != 0 && fadeFrame == 0 { prepareOutput(rate) }
        age &+= 1
        let layer = region!
        let loop = loops
        if loop && position >= Double(layer.pointee.loopEnd) {
            wrapped = true
            let begin = Double(layer.pointee.loopBegin)
            let length = Double(layer.pointee.loopEnd - layer.pointee.loopBegin)
            position = begin + fmod(position - begin, length)
        }
        if position >= Double(layer.pointee.length) { region = nil; return nil }
        guard audible, !delayed else { position += stride; return nil }
        return amplitude
    }

    @inline(__always)
    mutating func tick(_ bank: borrowing Bank, _ rate: Double, audible: Bool = true) -> Float {
        guard var amplitude = advanceClock(rate, audible: audible) else { return 0 }
        let sample = resampler.sample(bank, region!, position, loops, wrapped)
        position += stride
        amplitude = fminf(amplitude, lfoCeiling)
        if fadeFrame < fadeLength {
            amplitude *= Float(fadeFrame) / Float(fadeLength)
            fadeFrame += 1
        }
        return filter.process(sample) * gain * amplitude * modGain
    }

    mutating func render(_ bank: borrowing Bank, _ rate: Double, _ samples: UnsafeMutablePointer<Float>,
                         _ frames: Int, scratch: UnsafeMutablePointer<Float>) -> Int {
        // Group the exact control ticks of this request. A MIDI event always
        // ends the request, so cached pitch steps cannot pass a controller.
        var steps = SIMD4<Double>()
        let vibratoSteps = (dirtied || !steady) && frames >= 17 && frames <= 64 && region != nil &&
            pitchVibrato != 0 && pitchLFO == 0 && (envelopeHeld || (pitchEnv == 0 && filterEnv == 0)) &&
            filterLFO == 0 && !gsWave.active &&
            age >= glideEnd && pitchSweep.end == 0 && fadeFrame == fadeLength && expression == nil
        if vibratoSteps {
            // Keep the normal pitch evaluation order. Rounding the route
            // before the vibrato is added changes long-running phase.
            let offset = Double(pitchEnv * modulation.level)
            var i = (16 - Int(age & 15)) & 15
            if i == 0 && dirtied { i = 16 }
            while i < frames {
                let pitch = cents + Double(pitchVibrato * vibrato.value(age &+ UInt64(i))) + offset
                steps[i / 16] = stepForPitch(rate, pitch)
                i += 16
            }
        }
        var n = 0
        while n < frames, let layer = region {
            var count = min(frames - n, 16 - Int(age & 15))
            let available = modulation.limit(volume.limit(count))
            if available >= 1 && volume.stage != .done && fadeFrame == fadeLength {
                count = available
                if volume.stage == .delay {
                    count = silentSpan(layer, count)
                    if count == 0 {
                        samples[n] = tick(bank, rate)
                        n += 1
                        continue
                    }
                    (samples + n).update(repeating: 0, count: count)
                    volume.move(count)
                    modulation.move(count)
                    age &+= UInt64(count)
                    n += count
                    continue
                }
                if dirtied || (!steady && age & 15 == 0) {
                    if vibratoSteps && !dirtied {
                        stride = steps[n / 16]
                        resampler.setStride(stride)
                        // An independent amplitude LFO cannot affect the
                        // cached pitches. Sample it on the original ticks.
                        if hasVolumeLFO {
                            controlMod = lfo.value(age)
                            applyTremolo()
                        }
                    } else {
                        control(rate, modulation.level, audible: true)
                    }
                }
                let loop = loops
                var filtered = Filtered(filter: filter, amplitude: SIMD2(volume.level, modulation.level),
                                        multiplier: SIMD2(volume.multiplier, modulation.multiplier),
                                        delta: SIMD2(volume.delta, modulation.delta), gain: gain, modGain: modGain,
                                        ceiling: lfoCeiling)
                var unfiltered = Unfiltered(volume, gain, lfoCeiling, modGain)
                // A steady voice can cross the next control tick but not an
                // envelope boundary. Otherwise stop at the first of the two.
                var length = count
                if steady {
                    length = frames - n
                    if volume.remaining != 0 { length = min(length, volume.remaining) }
                    if modulation.remaining != 0 { length = min(length, modulation.remaining) }
                }
                let output = samples + n
                var success: Bool
                while true {
                    if filter.bypass {
                        success = resampler.span(bank, layer, &position, stride, loop, wrapped, output, length,
                                                 scratch: scratch, processor: &unfiltered)
                    } else {
                        success = resampler.span(bank, layer, &position, stride, loop, wrapped, output, length,
                                                 scratch: scratch, processor: &filtered)
                    }
                    // Only inspect wraps on the slow path. A crossing
                    // can still have a usable prefix. Keep exactly the
                    // scalar tick's wrap, including the first attack.
                    if success { break }
                    if loop {
                        let end = Double(layer.pointee.loopEnd)
                        if position >= end {
                            wrapped = true
                            let begin = Double(layer.pointee.loopBegin)
                            position = begin + fmod(position - begin, end - begin)
                            if position < end { continue }
                        } else if position.plusProduct(Double(length &- 1), stride) >= end {
                            // A fractional final interval still contains one sample.
                            // span verifies the last position with repeated additions.
                            let prefix = max(1, Int(((end - position) / stride).rounded(.up)))
                            if prefix < length {
                                length = prefix
                                count = min(count, prefix)
                                continue
                            }
                        }
                    }
                    if length == count { break }
                    length = count
                }
                if success {
                    count = length
                    if !filter.bypass {
                        if modulation.remaining != 0 {
                            modulation.commitModulation(count, filtered.amplitude.y)
                        }
                        filter = filtered.filter
                        volume.level = filtered.amplitude.x
                    } else {
                        modulation.move(count)
                        volume.level = unfiltered.level
                    }
                    if volume.remaining != 0 { volume.remaining -= count }
                    age &+= UInt64(count)
                    n += count
                    continue
                }
            }
            let end = n + (available == 0 ? 1 : count)
            while n < end && region != nil {
                samples[n] = tick(bank, rate)
                n += 1
            }
        }
        return n
    }

    mutating func advance(_ frames: Int, _ rate: Double) {
        // A control step, envelope transition or wrap takes the same tick
        // as an audible frame. Batch only the frames between these events.
        var frames = frames
        while frames != 0, let layer = region {
            if volume.stage == .done { region = nil; break }
            let count = min(frames, 16 - Int(age & 15))
            let n = silentSpan(layer, modulation.limit(volume.limit(count)))
            if n != 0 {
                volume.move(n)
                modulation.move(n)
                age &+= UInt64(n)
                frames -= n
            } else {
                _ = advanceClock(rate, audible: false)
                frames -= 1
            }
        }
        filter.x1 = 0
        filter.x2 = 0
        filter.y1 = 0
        filter.y2 = 0
        fadeFrame = 0
        fadeLength = UInt16((rate * 0.002).rounded())
    }
}
