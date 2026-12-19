// SPDX-License-Identifier: MIT
import Foundation
import simd

/// Final device/WAV output only. A shared gain preserves the stereo image on
/// loud chords. Raw PCM rendering bypasses this stage.
struct StereoLimiter {
    private var gain = 1.0
    private let recovery: Double

    init(sampleRate: Int) {
        recovery = 1 - exp(-1 / (0.080 * Double(sampleRate)))
    }

    mutating func process(_ samples: UnsafeMutableBufferPointer<Float>) {
        var i = 0
        // A small residual below unity can be too small to advance in
        // Double. Check the exact scalar step before bypassing quiet pairs.
        if gain == 1 || (Float(gain) == 1 && gain + (1 - gain) * recovery == gain) {
            let threshold = SIMD4<Float>(repeating: 0.999)
            while i + 16 <= samples.count {
                var safe = SIMDMask<SIMD4<Int32>>(repeating: true)
                var k = i
                while k < i + 16 {
                    let p = UnsafeRawPointer(samples.baseAddress! + k)
                    safe .&= simd_abs(p.loadUnaligned(as: SIMD4<Float>.self)) .< threshold
                    k += 4
                }
                if !all(safe) { break }
                i += 16
            }
        }
        for i in stride(from: i, to: samples.count, by: 2) {
            let left = samples[i], right = samples[i + 1]
            guard left.isFinite && right.isFinite else {
                samples[i] = 0
                samples[i + 1] = 0
                continue
            }
            let peak = Double(max(abs(left), abs(right)))
            gain += (1 - gain) * recovery
            if peak * gain > 0.999 { gain = 0.999 / peak }
            samples[i] = left * Float(gain)
            samples[i + 1] = right * Float(gain)
        }
    }
}
