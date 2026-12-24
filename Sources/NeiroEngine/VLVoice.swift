// SPDX-License-Identifier: MIT

// SF2 approximations of the controls described in the PLG100-VL manual,
// pp. 16–23. Only an explicitly selected VL tone can own this state.
// The acoustic coefficients are NeiroKit choices. A physical model would
// need a bore, driver and excitation parameters specific to each voice.
struct VLVoice {
    private var velocity: Float = 0
    private var salt: UInt32 = 0
    private var growl = Phase()
    private var formant = SIMD2<Double>()
    private var level = SIMD8<Float>()
    private var target = SIMD8<Float>()
    private var step = SIMD8<Float>()
    private var ramp = 0
    var onset: UInt64 = 0
    private var touchLength: UInt64 = 0
    private var attack = SIMD8<Float>()
    private var offset = SIMD2<Float>()

    mutating func start(_ rate: Double, _ velocity: Int, _ serial: UInt64) {
        self = VLVoice()
        // Use the part velocity before any zone forces a fixed value.
        self.velocity = Float(velocity) / 127
        salt = UInt32(truncatingIfNeeded: serial &* 747_796_405)
        growl.set(32, rate)
    }

    @inline(__always)
    private func response(_ v: SIMD16<Float>) -> SIMD8<Float> {
        let loss = v[0], lips = v[1], tongue = v[2], damping = v[8], absorption = v[9]
        // Full pressure and a centered embouchure leave tuning intact.
        // Darken the excitation as the tongue closes or the air column
        // loses high frequencies. Keep the SF2's filter and envelopes.
        let pitch = lips * 100 - loss * 15 - tongue * 8 - damping * 6 - absorption * 4
        let cutoff = lips * 900 - loss * 2_400 - tongue * 1_800 - damping * 1_200 - absorption * 3_600
        let attenuation = 1 - (1 - loss) * (1 - 0.875 * tongue) * (1 - 0.2 * damping)
        return SIMD8(attenuation, v[3], v[4], v[5], v[6], v[7], pitch, cutoff)
    }

    private func response(_ ch: Channel, attack: Bool) -> SIMD8<Float> {
        // The opt-in CC2 mapping has no other active sources. Use the
        // same pressure curve during the attack and on sustained notes.
        if ch.vlControls.breathOnly {
            var values = SIMD16<Float>()
            values[0] = 1 - ch.vlControls.system.breath(ch, velocity, attack)
            return response(values)
        }
        return response(ch.vlControls.values(ch, velocity, attack: attack))
    }

    private func remaining(_ frame: UInt64) -> Float {
        if frame <= onset { return 1 }
        return Float(onset + touchLength - frame) / Float(touchLength)
    }

    // The oscillator and filter use 16-frame control ticks. The mixer
    // follows the same voice clock at sample resolution, including seeks.
    func touch(_ age: UInt64, _ pitch: inout Double, _ cutoff: inout Float) -> Bool {
        if touchLength == 0 || age >= onset + touchLength { return false }
        let left = remaining(age)
        pitch += Double(offset.x * left)
        cutoff = cutoff.plusProduct(offset.y, left)
        return true
    }

    mutating func set(_ ch: Channel, _ rate: Double, _ initial: Bool, _ g: inout Generators) {
        let offsets = update(ch, rate, initial)
        g[.fineTune] += offsets.x
        g[.filterCutoff] += offsets.y
    }

    // Pitch and cutoff are the only generator offsets of a VL gesture.
    // Return both without copying the rest of the generator array.
    mutating func update(_ ch: Channel, _ rate: Double, _ initial: Bool) -> SIMD2<Float> {
        var next = response(ch, attack: false)
        let offsets = SIMD2(next[6], next[7])
        touchLength = 0
        if ch.vlControls.system.touch && ch.vlControls.uses(2) {
            touchLength = ch.vlControls.system.touchFrames(rate)
            attack = response(ch, attack: true)
            offset = SIMD2(attack[6] - next[6], attack[7] - next[7])
            attack[6] = 0
            attack[7] = 0
        }
        next[6] = 0
        next[7] = 0
        if initial {
            target = next
            level = next
            ramp = 0
        } else if next != target {
            // A short gain ramp on held notes avoids steps on dense
            // breath data. No lead-in or buffering at key-down.
            target = next
            ramp = max(1, Int(rate * 0.001))
            step = (next - level) / Float(ramp)
        }
        return offsets
    }

    mutating func skip() {
        formant = .zero
        level = target
        ramp = 0
    }

    // Address the noise by frame, so block boundaries and silent seeks
    // do not affect it. Multiplying the excitation keeps silence silent.
    @inline(__always)
    private func breath(_ frame: UInt32) -> Float {
        var n = (frame &+ salt) &* 747_796_405 &+ 2_891_336_453
        n = ((n >> ((n >> 28) + 4)) ^ n) &* 277_803_737
        return Float(Int32(bitPattern: (n >> 22) ^ n)) * (1.0 / 2_147_483_648)
    }

    @inline(never)
    mutating func apply(_ samples: UnsafeMutablePointer<Float>, _ frames: Int, _ age: UInt64, _ band: MonoSection) {
        let touched = touchLength > 0 && age < onset + touchLength
        if !touched && ramp == 0 && level == .zero { return }
        if gainOnly(level) && (ramp == 0 || (gainOnly(target) && gainOnly(step))) {
            if !touched {
                applyGain(samples, frames)
                return
            }
            if gainOnly(attack) {
                applyTouchGain(samples, frames, age)
                return
            }
        }
        applyEffects(samples, frames, age, band, touched: touched)
    }

    // Pressure-only Touch EG follows velocity into channel pressure.
    // Keep the 1 ms gain ramp separate from the handover so a change
    // during the attack starts at the correct controller level.
    private mutating func applyTouchGain(_ samples: UnsafeMutablePointer<Float>,
                                         _ frames: Int, _ age: UInt64) {
        formant = .zero
        let count = min(frames, Int(onset + touchLength - age))
        var loss = level[0]
        for i in 0..<count {
            if ramp > 0 {
                ramp -= 1
                loss = ramp == 0 ? target[0] : loss + step[0]
            }
            let value = loss.addingProduct(attack[0] - loss, remaining(age &+ UInt64(i)))
            samples[i] *= 1 - value.clamped(0, 1)
        }
        level[0] = loss
        if count < frames { applyGain(samples + count, frames - count) }
    }

    @inline(__always)
    private func gainOnly(_ v: SIMD8<Float>) -> Bool {
        var rest = v
        rest[0] = 0
        return rest == .zero
    }

    // A pressure-only voice needs the gain ramp, but none of the five
    // audio effects. Add the same rounded step at each frame, including
    // across callbacks. Once settled, the compiler can scale a whole run.
    private mutating func applyGain(_ samples: UnsafeMutablePointer<Float>, _ frames: Int) {
        formant = .zero
        var loss = level[0]
        let moving = min(ramp, frames)
        for i in 0..<moving {
            ramp -= 1
            loss = ramp == 0 ? target[0] : loss + step[0]
            samples[i] *= 1 - loss.clamped(0, 1)
        }
        level[0] = loss
        let gain = 1 - loss.clamped(0, 1)
        for i in moving..<frames { samples[i] *= gain }
    }

    @inline(never)
    mutating func applyEffects(_ samples: UnsafeMutablePointer<Float>, _ frames: Int, _ age: UInt64,
                               _ band: MonoSection, touched: Bool) {
        growl.position = age &* growl.increment
        for i in 0..<frames {
            if ramp > 0 {
                ramp -= 1
                self.level = ramp == 0 ? target : self.level + step
            }
            let frame = age &+ UInt64(i)
            var level = self.level
            if touched && frame < onset + touchLength {
                level = level.addingProduct(attack - level, SIMD8(repeating: remaining(frame)))
            }
            var x = samples[i]
            if level[1] != 0 {
                let driven = 3 * x / (1 + 2 * abs(x))
                x = x.plusProduct(driven - x, level[1])
            }
            if level[2] != 0 {
                let noise = breath(UInt32(truncatingIfNeeded: age) &+ UInt32(i))
                x = x.plusProduct(0.28 * level[2] * x, noise)
            }
            if level[3] != 0 { x *= 1 - 0.25 * level[3] * Float(1 + growl.sine()) }
            growl.position &+= growl.increment
            if level[4] != 0 {
                let wet = Float(band.step(Double(x), &formant))
                x = x.plusProduct(wet - x, level[4])
            } else {
                formant = .zero
            }
            if level[5] != 0 {
                let t = x / (0.25 + abs(x))
                x = x.plusProduct(0.125 * level[5], t * (1 - 2 * t * t))
            }
            samples[i] = x * (1 - level[0].clamped(0, 1))
        }
    }
}
