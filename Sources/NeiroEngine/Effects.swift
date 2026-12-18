// SPDX-License-Identifier: MIT
import Darwin

struct EffectSettings {
    var roomLevel: Float = 1, chorusLevel: Float = 1, feedback: Float = 1
    var chorusToRoom: Float = 0, chorusToDelay: Float = 0, delayToRoom: Float = 0
    var chorusRate: Float = 0.65, chorusDepth: Float = 0.003, chorusDelay: Float = 0.016, chorusFeedback: Float = 0
    var delayLevel: Float = 1, delayTime: Float = 0.34, delayFeedback: Float = 0.25
    var leftRatio: Float = 1 / 24, rightRatio: Float = 1 / 24
    var centerLevel: Float = 1, leftLevel: Float = 0, rightLevel: Float = 0
    var returnPan: Float = 0, chorusPan: Float = 0
    var delayEnabled = false
    var reverbType = 1, chorusType = 0x41
}

private struct Line {
    let samples: UnsafeMutablePointer<Float>
    let count: Int
    var pos = 0
    var output: UnsafePointer<Float>

    init(_ count: Int, _ storage: Storage) throws {
        samples = try storage.allocate(Float.self, count: count)
        self.count = count
        output = UnsafePointer(samples)
    }

    mutating func clear(_ silence: UnsafePointer<Float>) {
        output = silence
        pos = 0
    }

    @inline(__always)
    mutating func move(_ frames: Int) {
        pos += frames
        if pos >= count {
            pos -= count
            output = UnsafePointer(samples)
        }
    }

    @inline(__always)
    func tap(_ distance: Double, available: Int = .max) -> Float {
        let index = Double(pos + count) - distance.clamped(1, Double(count - 1))
        var i = Int(index)
        let frac = Float(index - Double(i))
        let age = pos + count - i
        if i >= count { i -= count }
        // A first fractional echo can straddle the reset. Do not read
        // the older point in that case, or the current write slot at 1.
        let j = i + 1 == count ? 0 : i + 1
        if age > available { return age == available &+ 1 && frac != 0 ? samples[j] * frac : 0 }
        if age == 1 { return samples[i] }
        return samples[i].plusProduct(samples[j] - samples[i], frac)
    }
}

@inline(__always)
private func mixReturn(_ a: Float, _ b: Float, _ pan: Float, _ left: inout Float, _ right: inout Float) {
    left = left.plusProduct(a, min(1, 1 - pan))
    right = right.plusProduct(b, min(1, 1 + pan))
}

// The four reflections have different lengths but share a sample clock.
// Advance all feedback paths in SIMD lanes without changing the mix order.
private struct Room {
    var a, b, c, d: Line
    let silence: UnsafePointer<Float>
    var damp = SIMD4<Float>.zero

    init(_ rate: Double, _ storage: Storage) throws {
        a = try Line(Int(rate * 0.0297) | 1, storage)
        b = try Line(Int(rate * 0.0371) | 1, storage)
        c = try Line(Int(rate * 0.0411) | 1, storage)
        d = try Line(Int(rate * 0.0437) | 1, storage)
        let zero = try storage.buffer(repeating: Float(0), count: d.count)
        silence = UnsafePointer(zero.baseAddress!)
    }

    mutating func clear() {
        // All four cursors write consecutively. Read a common silent
        // line until each one has completed its own first lap.
        a.clear(silence)
        b.clear(silence)
        c.clear(silence)
        d.clear(silence)
        damp = .zero
    }

    var contiguous: Int {
        min(min(a.count - a.pos, b.count - b.pos), min(c.count - c.pos, d.count - d.pos))
    }

    @inline(__always)
    mutating func move(_ frames: Int) {
        a.move(frames)
        b.move(frames)
        c.move(frames)
        d.move(frames)
    }

    @discardableResult
    @inline(__always)
    mutating func reflect(_ input: Float, _ offset: Int, _ s: EffectSettings,
                          _ left: inout Float, _ right: inout Float) -> Float {
        let i = a.pos + offset, j = b.pos + offset, k = c.pos + offset, m = d.pos + offset
        let x = SIMD4(a.output[i], b.output[j], c.output[k], d.output[m])
        let feedback = SIMD4<Float>(0.76, 0.71, 0.68, 0.66) * s.feedback
        damp = damp.plusProduct(.init(repeating: 0.55), x - damp)
        let next = SIMD4(repeating: input).plusProduct(damp, feedback)
        a.samples[i] = next.x
        b.samples[j] = next.y
        c.samples[k] = next.z
        d.samples[m] = next.w
        let gain: Float = s.reverbType != 0 ? 0.17 * s.roomLevel : 0
        mixReturn(gain * (x.x + x.y - x.z + x.w), gain * (x.x - x.y + x.z + x.w), s.returnPan, &left, &right)
        return gain * (x.x + x.w)
    }
}

struct Effects {
    private let rate: Double
    private var room: Room
    private var chorusLine, delayLine: Line
    private var delayFilled = 0, tail = 0
    private var phase = 0.0
    private var chorusFilled = 0
    var xg: XGRack
    var system: XGSystem
    var returns: GSReturns
    var insertion: GSInsertion
    var mtReverb = SIMD4<UInt8>(0, 5, 3, 0)
    var settings = EffectSettings()
    var eq: Equalizer

    init(rate: Double, primary: Bool, storage: Storage) throws {
        self.rate = rate
        room = try Room(rate, storage)
        eq = try Equalizer(rate: rate, storage: storage)
        chorusLine = try Line(Int(rate * 0.06), storage)
        // GS side taps allow up to five times the center delay.
        delayLine = try Line(Int(rate * 5) + 2, storage)
        let curves = try XGCurves(rate, storage)
        xg = try XGRack(rate: rate, corners: eq.corners, curves: curves, primary: primary, storage: storage)
        returns = try GSReturns(rate, storage)
        system = try XGSystem(rate, eq.corners, curves, primary: primary, storage: storage)
        insertion = try GSInsertion(rate: rate, history: xg.history, corners: eq.corners,
                                    curves: curves, storage: storage)
        clearShared()
    }

    var hasTail: Bool { tail > 0 || xg.hasTail || system.hasTail || insertion.hasTail || eq.hasTail }

    mutating func clear() {
        xg.clear()
        system.clear()
        insertion.clear()
        eq.clear()
        clearShared()
    }

    mutating func clearShared() {
        room.clear()
        returns.clear()
        chorusLine.pos = 0
        chorusFilled = 0
        delayLine.pos = 0
        delayFilled = 0
        phase = 0
        tail = 0
    }

    mutating func reset(_ profile: Int, _ dual: Bool) {
        clearShared()
        system.restore(XGSystemPrograms(), enabled: profile == Profile.xg)
        xg.restore(XGPrograms(), VariationSettings())
        if profile == Profile.xg { xg.parameter(0x40, 5 << 7) }
        insertion.restore(GSInsertionSettings())
        eq.restore(EQSettings())
        settings = EffectSettings()
        returns.configure(GSReturnSettings())
        mtReverb = .init(0, 5, 3, 0)
        settings.delayEnabled = !dual && (profile == Profile.sc88 || profile == Profile.pro || profile == Profile.map55)
        if Profile.isGS(profile) {
            gsParameter(0x38, 2)
            if settings.delayEnabled { settings.delayFeedback = 16 / 68 }
        }
        if profile == Profile.mt32 { setMTReverb(mtReverb) }
    }

    mutating func setReturns(_ edits: GSReturnSettings) {
        if returns.echo != (edits.character >= 6) { room.clear() }
        returns.configure(edits)
        if tail > 0 && returns.echo { tail = max(tail, returns.duration) }
    }

    @inline(__always)
    private func tap(_ time: Float) -> Float {
        let frames = max(1, rate * Double(time))
        return frames <= Double(delayFilled) ? delayLine.tap(frames) : 0
    }

    private mutating func delayed(_ input: Float, _ left: inout Float, _ right: inout Float) -> Float {
        if input == 0 && delayFilled == 0 { return 0 }
        let s = settings
        let center = tap(s.delayTime)
        var l = tap(s.delayTime * s.leftRatio), r = tap(s.delayTime * s.rightRatio)
        delayLine.samples[delayLine.pos] = input.plusProduct(center, s.delayFeedback)
        delayLine.move(1)
        if delayFilled < delayLine.count { delayFilled += 1 }
        l = (l * s.leftLevel).plusProduct(center, s.centerLevel) * (0.5 * s.delayLevel)
        r = (r * s.rightLevel).plusProduct(center, s.centerLevel) * (0.5 * s.delayLevel)
        left += l
        right += r
        return (l + r) * 0.5
    }

    mutating func apply(_ mix: Mix, _ frames: Int) {
        if system.active {
            system.apply(mix, frames, settings)
            return
        }
        let processSends = mix.sends != 0 || tail > 0 || insertion.hasTail
        let gsEQ = eq.active && !eq.master
        if insertion.mask != 0 || insertion.hasTail { insertion.process(mix, frames, equalize: gsEQ, bands: eq.settings.gs) }
        else { insertion.advance(frames) }
        if gsEQ { eq.apply(mix, frames) }
        if !processSends { return }
        // Specialize once per block. Leave default reverb and the direct
        // attack path free of per-sample parameter checks.
        if returns.processing { shared(mix, frames, extended: true) }
        else { shared(mix, frames, extended: false) }
    }

    @inline(__always)
    private mutating func shared(_ mix: Mix, _ frames: Int, extended: Bool) {
        let s = settings
        let tau = 2 * Double.pi
        let step = tau * Double(s.chorusRate) / rate
        let echo = extended && returns.echo
        let toChorus = extended ? returns.toChorus(s) : 0
        let lifetime = max(Int(rate * (s.delayEnabled ? 10 : 4)), echo ? returns.duration : 0)
        // For reverb alone, run to the nearest wrap. Keep the chorus clock
        // advancing in sample order for a later CC93.
        if !extended && mix.sends <= 1 && tail > frames && chorusFilled == 0 && delayFilled == 0 &&
            mtReverb[0] != 3 {
            var offset = 0
            while offset < frames {
                let count = min(frames - offset, room.contiguous)
                for j in 0..<count {
                    let i = offset + j, input = mix.room[i]
                    if input != 0 { tail = lifetime }
                    phase += step
                    if phase >= tau { phase -= tau }
                    room.reflect(input, j, s, &mix.left[i], &mix.right[i])
                    tail -= 1
                }
                room.move(count)
                offset += count
            }
            chorusLine.move(frames)
            return
        }
        for i in 0..<frames {
            var l = mix.left[i], r = mix.right[i]
            var reverb = mix.room[i], chorus = mix.chorus[i], delay = mix.delay[i]
            if mtReverb[0] == 3 {
                delay = reverb
                reverb = 0
            }
            if reverb != 0 || chorus != 0 || (s.delayEnabled && delay != 0) { tail = lifetime }
            if tail > 0 {
                // Once started, process the chorus even after CC93 drops.
                var regeneration: Float = 0
                if chorusFilled > 0 || chorus != 0 || toChorus != 0 {
                    let mod = sin(phase) * Double(s.chorusDepth)
                    let cl = chorusLine.tap(rate * (Double(s.chorusDelay) + mod), available: chorusFilled)
                    let cr = chorusLine.tap(rate * (Double(s.chorusDelay) + 0.003 - mod), available: chorusFilled)
                    if chorusFilled < chorusLine.count { chorusFilled += 1 }
                    let mean = (cl + cr) * 0.5
                    regeneration = mean
                    if toChorus == 0 {
                        let input = extended ? returns.chorus(chorus) : chorus
                        chorusLine.samples[chorusLine.pos] = input.plusProduct(mean, s.chorusFeedback)
                    }
                    let gain: Float = s.chorusType != 0 ? 0.45 * s.chorusLevel : 0
                    mixReturn(gain * cl, gain * cr, s.chorusPan, &l, &r)
                    reverb = reverb.plusProduct(mean * gain, s.chorusToRoom)
                    delay = delay.plusProduct(mean * gain, s.chorusToDelay)
                }
                phase += step
                if phase >= tau { phase -= tau }
                if s.delayEnabled {
                    let input = extended ? returns.delay(delay) : delay
                    reverb = reverb.plusProduct(delayed(input, &l, &r), s.delayToRoom)
                }
                let input = extended ? returns.room(reverb) : reverb
                let wet: Float
                if echo {
                    wet = returns.echoes(input, s.roomLevel, &l, &r)
                } else {
                    wet = room.reflect(input, 0, s, &l, &r)
                    room.move(1)
                }
                if toChorus != 0 {
                    // Read both chorus taps before writing the current frame.
                    // This breaks the loop without delaying the dry mix.
                    let source = returns.chorus(chorus.plusProduct(wet, toChorus))
                    chorusLine.samples[chorusLine.pos] = source.plusProduct(regeneration, s.chorusFeedback)
                }
                chorusLine.move(1)
                tail -= 1
                if tail == 0 { clearShared() }
            }
            mix.left[i] = l
            mix.right[i] = r
        }
    }
}
