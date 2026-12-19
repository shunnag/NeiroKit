// SPDX-License-Identifier: MIT
import Darwin

// Measure both output layouts in isolation. Every iteration includes
// restoring the input block and sampling one output for a rolling checksum.
// The scalar reference in the tests checks all values and the planar state.
@main private struct LimiterTrials {
    static func main() {
        let rate = 48000
        let recovery = 1 - exp(-1 / (0.080 * Double(rate)))
        for n in [64, 128, 1024] {
            let source = UnsafeMutablePointer<Float>.allocate(capacity: 2 * n)
            let out = UnsafeMutablePointer<Float>.allocate(capacity: 2 * n)
            source.initialize(repeating: 0.4375, count: 2 * n)
            out.initialize(repeating: 0, count: 2 * n)
            defer { source.deallocate(); out.deallocate() }
            let interleaved = UnsafeMutableBufferPointer(start: out, count: 2 * n)
            for stereo in [false, true] {
                for stage in ["quiet", "rested", "loud"] {
                    var limiter = StereoLimiter(sampleRate: rate)
                    var gain = 1.0
                    var checksum: UInt64 = 0
                    @inline(never)
                    func block() {
                        out.update(from: source, count: 2 * n)
                        if stereo { limiter.process(interleaved) }
                        else { gain = limitPlanar(out, out + n, UInt32(n), gain, recovery) }
                    }
                    // Warm-up never consumes the initial loud peak in the
                    // quiet case. In the rested case, keep the exact gain
                    // reached by the engine after three seconds of audio.
                    if stage != "quiet" {
                        source[1] = -4
                        block()
                        source[1] = 0.25
                        if stage == "rested" {
                            for _ in 0..<(3 * rate / n) { block() }
                            precondition(stereo || Float(gain) == 1)
                        }
                    }
                    if stage == "loud" { source[1] = 1.625 }
                    let iterations = 4_194_304 / n
                    for _ in 0..<1024 { block() }
                    let start = threadNS()
                    for j in 0..<iterations {
                        block()
                        checksum &+= UInt64(out[j % n].bitPattern)
                    }
                    let ns = threadNS() - start
                    let layout = stereo ? "interleaved" : "planar"
                    let state = stereo ? "-" : String(gain.bitPattern)
                    let mean = Double(ns) / Double(iterations)
                    print("\(n),\(layout),\(stage),\(checksum),\(state),\(mean)")
                    source[1] = 0.4375
                }
            }
        }
    }
}
