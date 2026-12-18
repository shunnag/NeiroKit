// SPDX-License-Identifier: MIT
import Darwin

// MU100 Sound List, tables 8–10. There is no lookahead or block detector.
// Use a common envelope on both channels so the image does not jump as
// either side crosses the threshold. Only the insertion block sums to mono.
struct Dynamics {
    private var attack = 0.0, release = 0.0, peakDecay = 0.0
    private var threshold = 1.0, slope = 0.0, output = 1.0
    private var envelope = 0.0, gain = 1.0
    private var gate = false

    mutating func configure(_ p: XGProgram, _ curves: XGCurves) {
        let ratios = SIMD8<Double>(1, 1.5, 2, 3, 5, 7, 10, 20)
        let base = p.msb == 0x49 ? 12 : (p.msb == 0x60 ? 11 : 1)
        gate = p.msb == 0x54
        attack = curves.attack[p[base]]
        release = curves.release[p[base + 1]]
        threshold = pow(10, Double(p[base + 2] - 127) / 20)
        slope = gate ? 0 : 1 / ratios[p[base + 3]] - 1
        peakDecay = curves.peakDecay
        output = base > 1 ? 1 : Double(p[gate ? 4 : 5]) / 64
        clear()
    }

    // SC-88Pro has a unitless Attack/Sustain pair on the compressor
    // and a four-position Ratio on the limiter. The time and knee curves
    // below are approximations. Neither sidechain delays the audio.
    mutating func configureGS(limiter: Bool, a: UInt8, b: UInt8, c: UInt8, post: UInt8,
                              curves: XGCurves) {
        gate = false
        peakDecay = curves.peakDecay
        if limiter {
            let inverse = SIMD4<Double>(2.0 / 3.0, 0.5, 0.25, 0.01)
            attack = 1
            threshold = exp2(Double(Int(a) - 127) * (6.0 / 127))
            slope = inverse[Int(b)] - 1
            release = curves.release[Int(c) >> 3]
            output = exp2(Double(post) * (6.0 / 6.020599913279624))
        } else {
            attack = curves.attack[Int(a) * curves.attack.count / 128]
            release = curves.release[15 - (Int(b) >> 3)]
            let sustain = Double(b) / 127
            threshold = exp2(-1.5 - sustain * 3.5)
            slope = -0.75
            output = exp2(sustain * 1.5 + Double(post) * (6.0 / 6.020599913279624))
        }
    }

    var settled: Bool { envelope < threshold * 0.1 && abs(gain - (gate ? 0 : 1)) < 1e-6 }

    mutating func clear() {
        envelope = 0
        gain = gate ? 0 : 1
    }

    mutating func process(_ pair: SIMD2<Double>, stereo: Bool) -> SIMD2<Double> {
        let mono = 0.5 * (pair.x + pair.y)
        let level = stereo ? max(abs(pair.x), abs(pair.y)) : abs(mono)
        envelope = max(level, envelope * peakDecay)
        let target: Double
        let coefficient: Double
        if gate {
            target = ((envelope / threshold - 0.8) * 5).clamped(0, 1)
            coefficient = target > gain ? attack : release
        } else {
            target = envelope <= threshold || slope == 0 ? 1 : exp2(log2(envelope / threshold) * slope)
            coefficient = target < gain ? attack : release
        }
        gain = gain.addingProduct(target - gain, coefficient)
        return (stereo ? pair : SIMD2(repeating: mono)) * (output * gain)
    }
}
