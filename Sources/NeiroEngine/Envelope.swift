// SPDX-License-Identifier: MIT
import Darwin

// Preserve a single rounding on Apple silicon and separate operations on
// the baseline Intel slice. Feedback filters are sensitive to this choice.
extension Float {
    @inline(__always)
    func plusProduct(_ a: Float, _ b: Float) -> Float {
        #if arch(arm64)
        addingProduct(a, b)
        #else
        self + a * b
        #endif
    }

    @inline(__always)
    func clamped(_ low: Float, _ high: Float) -> Float { min(high, max(low, self)) }
}

extension Double {
    @inline(__always)
    func plusProduct(_ a: Double, _ b: Double) -> Double {
        #if arch(arm64)
        addingProduct(a, b)
        #else
        self + a * b
        #endif
    }

    @inline(__always)
    func clamped(_ low: Double, _ high: Double) -> Double { min(high, max(low, self)) }
}

func timeFrames(_ rate: Double, _ timecents: Float) -> Int {
    if timecents <= -32_768 { return 0 }
    if timecents <= -12_000 { return Int((rate / 1024).rounded()) }
    let seconds = exp2(Double(min(timecents, 8000)) / 1200)
    return Int((rate * seconds).rounded())
}

struct Envelope {
    enum Stage { case delay, attack, hold, decay, sustain, release, done }
    var stage: Stage = .done
    var remaining = 0, attackFrames = 0, holdFrames = 0, decayFrames = 0, releaseFrames = 0
    var level: Float = 0, target: Float = 0, delta: Float = 0, multiplier: Float = 1
    var isVolume = false

    // The two call sites select different fixed sets of generators.
    // Keep the indices constant so accessing a SIMD64 lane does not
    // spill the entire vector for every stage.
    @inline(__always)
    mutating func start(_ rate: Double, _ g: borrowing Generators, _ key: Int, volume: Bool) {
        let first = (volume ? Generator.volDelay : Generator.modDelay).rawValue
        isVolume = volume
        stage = .delay
        remaining = timeFrames(rate, g.values[first])
        level = 0
        delta = 0
        multiplier = 1
        attackFrames = timeFrames(rate, g.values[first + 1])
        holdFrames = timeFrames(rate, g.values[first + 2].plusProduct(Float(60 - key), g.values[first + 6]))
        decayFrames = timeFrames(rate, g.values[first + 3].plusProduct(Float(60 - key), g.values[first + 7]))
        let sustain = g.values[first + 4]
        target = volume ? powf(10, -sustain.clamped(0, 1440) / 200) : 1 - (sustain / 1000).clamped(0, 1)
        releaseFrames = timeFrames(rate, g.values[first + 5])
    }

    mutating func advance() {
        multiplier = 1
        delta = 0
        switch stage {
        case .delay:
            stage = .attack
            remaining = attackFrames
            if remaining > 0 { delta = 1 / Float(remaining) }
        case .attack:
            stage = .hold
            level = 1
            remaining = holdFrames
        case .hold:
            stage = .decay
            if isVolume {
                // SF2 decay specifies the time for a 100 dB drop.
                remaining = Int(Float(decayFrames) * (-log10f(target) / 5))
                if remaining > 0 { multiplier = powf(10, -5 / Float(decayFrames)) }
            } else {
                remaining = Int(Float(decayFrames) * (1 - target))
                if remaining > 0 { delta = -1 / Float(decayFrames) }
            }
        case .decay:
            stage = .sustain
            level = target
        case .release:
            stage = .done
            level = 0
        case .done, .sustain: break
        }
    }

    mutating func finish(_ fastFrames: Int = 0) {
        if stage == .done || (stage == .release && fastFrames == 0) { return }
        stage = .release
        remaining = fastFrames == 0 ? releaseFrames : fastFrames
        if remaining == 0 || level <= 0 {
            remaining = 0
            advance()
            return
        }
        delta = 0
        multiplier = 1
        if isVolume {
            multiplier = powf(10, -5 / Float(remaining))
        } else {
            // SF2 generator 30 sets the time for a *full* modulation
            // excursion. At half height the same slope reaches zero
            // in half the time. Preserve the fractional final frame.
            level = min(level, 1)
            let duration = Double(level) * Double(remaining)
            delta = -1 / Float(remaining)
            remaining = Int(duration.rounded(.up))
            target = Float(duration - Double(remaining))
        }
    }

    // Evaluate from the frame count instead of accumulating a Float
    // slope over a potentially multi-million-frame tail. During release,
    // target is the fractional correction to the remaining frame count.
    @inline(__always)
    func releaseLevel(_ frames: Int) -> Float {
        frames > 0 ? (Float(frames) + target) * -delta : 0
    }

    @inline(__always)
    mutating func commitModulation(_ n: Int, _ accumulated: Float) {
        remaining -= n
        level = stage == .release ? releaseLevel(remaining) : accumulated
    }

    // The caller stops at the next stage boundary. Keep next()'s rounding.
    @inline(__always)
    mutating func move(_ n: Int) {
        if remaining == 0 || n == 0 { return }
        remaining -= n
        if stage == .release && !isVolume { level = releaseLevel(remaining); return }
        if delta == 0 && multiplier == 1 { return }
        for _ in 0..<n { level = delta.plusProduct(level, multiplier) }
    }

    @inline(__always)
    mutating func next() -> Float {
        while remaining == 0 && stage != .sustain && stage != .done { advance() }
        let output = level
        if remaining > 0 {
            remaining -= 1
            level = stage == .release && !isVolume ? releaseLevel(remaining) : delta.plusProduct(level, multiplier)
        }
        return output
    }
}

struct Filter {
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    var b0 = 1.0, a1 = 0.0, a2 = 0.0
    var previousCutoff: Float = -1, previousQ: Float = -1
    // A filter envelope moves cutoff without changing resonance.
    private var resonance = 1.0
    var bypass = true

    mutating func configure(_ rate: Double, _ cutoff: Float, _ quality: Float) {
        let cents = cutoff.clamped(1500, 13_500), q = quality.clamped(0, 960)
        if cents == previousCutoff && q == previousQ { return }
        previousCutoff = cents
        if previousQ != q {
            previousQ = q
            resonance = q == 0 ? 1 : pow(10.0, Double(min(q, 400)) / 200)
        }
        let frequency = 8.1757989156 * exp2(Double(cents) / 1200)
        let off = (cents >= 13_500 || frequency >= rate * 0.49) && q == 0
        if off != bypass {
            x1 = 0
            x2 = 0
            y1 = 0
            y2 = 0
        }
        bypass = off
        if off { return }
        let angle = 2 * Double.pi * min(0.48, frequency / rate)
        let alpha = sin(angle) / (1.41421356237 * resonance)
        let cosine = cos(angle), a0 = 1 + alpha
        b0 = (1 - cosine) / (2 * a0 * sqrt(resonance))
        a1 = -2 * cosine / a0
        a2 = (1 - alpha) / a0
    }

    @inline(__always)
    mutating func processActive(_ x: Float) -> Float {
        let input = Double(x).plusProduct(2, x1) + x2
        let y = (-(a1 * y1)).plusProduct(b0, input).plusProduct(-a2, y2)
        x2 = x1
        x1 = Double(x)
        y2 = y1
        y1 = y
        return Float(y)
    }

    @inline(__always)
    mutating func process(_ x: Float) -> Float { bypass ? x : processActive(x) }
}

struct LFO {
    var speed = 0.0
    var origin = 0.25
    var delayFrames: UInt64 = 0

    mutating func setup(_ rate: Double, _ delay: Float, _ frequency: Float, _ hzOffset: Float, _ age: UInt64) {
        delayFrames = UInt64(timeFrames(rate, delay))
        let ratio = frequency == 0 ? 1 : exp2(Double(frequency.clamped(-16_000, 4500)) / 1200)
        let next = max(0, 8.1757989156 * ratio + Double(hzOffset)) / rate
        if age > delayFrames && speed != next {
            // A rate edit must not jump to the new frequency's phase as
            // if it had been running since the beginning of the note.
            let phase = origin.plusProduct(Double(age - delayFrames), speed - next)
            origin = phase - floor(phase)
        }
        speed = next
    }

    @inline(__always)
    func value(_ frame: UInt64) -> Float {
        if frame <= delayFrames { return 0 }
        let cycle = origin.plusProduct(Double(frame - delayFrames), speed)
        return Float(1.0.plusProduct(-4, abs(cycle - floor(cycle) - 0.5)))
    }
}
