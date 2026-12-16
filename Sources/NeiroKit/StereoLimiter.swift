// SPDX-License-Identifier: MIT
import Foundation

/// Final device/WAV output only. A shared gain preserves the stereo image on
/// loud chords. No lookahead or delay is added to the emulator's raw PCM path.
struct StereoLimiter {
    private var gain = 1.0
    private let recovery: Double

    init(sampleRate: Int) {
        recovery = 1 - exp(-1 / (0.080 * Double(sampleRate)))
    }

    mutating func process(_ samples: UnsafeMutableBufferPointer<Float>) {
        for i in stride(from: 0, to: samples.count, by: 2) {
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
