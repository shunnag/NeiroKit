// SPDX-License-Identifier: MIT
import Darwin

// MU100 Sound List, tables 8–10. There is no lookahead or block detector.
// Use a common envelope on both channels so the image does not jump as
// either side crosses the threshold. Only the insertion block sums to mono.
struct XGDynamics {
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
