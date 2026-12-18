// SPDX-License-Identifier: MIT
import Darwin

// Two intentionally band-limited low-resolution processors. Sound
// sources for Lo-Fi 2 are deterministic and synthesized on demand.
struct GSLoFi {
    typealias Pair = SIMD2<Double>
    private var input = StereoSection(), output = StereoSection()
    private var second = false, filter = false
    private var hold = 0.0, interval = 0.0, scale = 0.0, wet = 0.0
    private var value = Pair.zero
    private var radio = 0.0, grain = 0.0, pink = false, randomClicks = false
    private var noiseLevel = SIMD4<Double>.zero, damping = SIMD4<Double>.zero
    private var tone = SIMD4<Double>.zero, color = SIMD4<Double>.zero
    private var hum = Phase(), disc = Phase()
    private var crackle = 0.0, fade = 0.0, chance: UInt32 = 0
    private var seed: UInt32 = 0x3527a1b9
    private(set) var noisy = false

    mutating func clear() {
        input.clear()
        output.clear()
        hold = 0
        value = .zero
        tone = .zero
        color = .zero
        crackle = 0
        seed = 0x3527a1b9
        hum.position = 0
        disc.position = 0
    }

    var drained: Bool {
        input.drained && output.drained && value == .zero &&
            (tone * tone).max() < 1e-40 && abs(crackle) < 1e-20
    }

    mutating func configure(_ type: UInt16, _ p: SIMD32<UInt8>, _ gs: GSCurves,
                            _ rate: Double, updateFilters: Bool) {
        second = type == 0x0173
        let n = Int(p[second ? 3 : 4])
        let bitCount = second ? 12 - n : 13 - n
        interval = max(1, rate / 44100 * Double(1 + n))
        scale = Double(1 << (bitCount - 1))
        wet = Double(p[0x12]) / 127
        if !second {
            filter = true
            noisy = false
            if updateFilters {
                input = StereoSection(.lowPass, corner: gs.cutoff((15 - p[3] * 2) * 8))
                output = StereoSection(.lowPass, corner: gs.cutoff((15 - p[5] * 2) * 8))
            }
            return
        }
        filter = p[4] != 0
        if updateFilters {
            input = StereoSection()
            output = filter ? StereoSection(p[4] == 1 ? .lowPass : .highPass,
                                             corner: gs.cutoff(p[5])) : StereoSection()
        }
        radio = Double(p[6]) / 127
        grain = radio * Double(p[7]) / 127
        pink = p[8] == 1
        noiseLevel = SIMD4(Double(p[10]), Double(p[13]), Double(p[16]), grain * 127) / 127
        noisy = wet > 0 && p[0x16] != 0 && noiseLevel.max() > 0
        for i in 0..<3 {
            let cutoff = p[9 + 3 * i]
            let k = gs.cutoff(cutoff)
            damping[i] = cutoff >= 120 ? 1 : 2 * k / (1 + 2 * k)
        }
        damping.w = 1
        let speeds = SIMD4<Double>(100.0 / 3, 45, 78, 33)
        disc.set(speeds[Int(p[11])] / 60, rate)
        hum.set(p[14] == 0 ? 50 : 60, rate)
        randomClicks = p[11] == 3
        chance = UInt32(min(1, 6 / rate) * 4294967295)
        fade = exp2(-1800 / rate)
    }

    private mutating func random() -> Double {
        seed ^= seed << 13
        seed ^= seed >> 17
        seed ^= seed << 5
        return Double(Int32(bitPattern: seed)) / 2147483648
    }

    private mutating func noise() -> Double {
        let white = random()
        var broadband = white
        if pink {
            let poles = SIMD4<Double>(0.995, 0.966, 0.82, 0.41)
            color = color * poles + white * SIMD4(0.037,0.09,0.2,0.36)
            broadband = (color.sum() + white * 0.32) * 0.42
        }
        if randomClicks ? seed < chance : disc.position < disc.increment {
            crackle = random()
        } else {
            crackle *= fade
        }
        let source = SIMD4(broadband, crackle, hum.sine(), random())
        disc.advance(1)
        hum.advance(1)
        tone += (source - tone) * damping
        return (tone * noiseLevel * SIMD4(0.053, 0.17, 0.039, 0.09)).sum()
    }

    mutating func process(_ x: Pair, generate: Bool) -> Pair {
        let source = second ? x : input.step(x)
        if hold <= 0 {
            let pair = source * scale
            value = Pair(pair.x.rounded(), pair.y.rounded()) / scale
            hold += interval
        }
        hold -= 1
        var effect = filter ? output.step(value) : value
        if second {
            effect *= 1 - 0.9 * radio
            if noisy && generate { effect += noise() }
            else {
                tone *= 1 - damping
                crackle *= fade
            }
        }
        return x * (1 - wet) + effect * wet
    }
}
