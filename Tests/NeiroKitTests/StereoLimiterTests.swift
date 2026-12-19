// SPDX-License-Identifier: MIT
@testable import NeiroKit
import Darwin
import Testing

@Test func loudChordsKeepTheirStereoBalanceAndRecover() {
    var limiter = StereoLimiter(sampleRate: 48000)
    var pcm: [Float] = [0.25, -0.5, 5.0, -2.5, 0.25, -0.5]
    pcm.withUnsafeMutableBufferPointer { limiter.process($0) }
    #expect(pcm[0] == 0.25 && pcm[1] == -0.5)
    #expect(pcm[2] > 0.99 && pcm[2] < 1)
    #expect(pcm[3] == -0.5 * pcm[2])
    #expect(pcm[4] < 0.1 && pcm[5] == -2 * pcm[4])
    var tail = [Float](repeating: 0.25, count: 96000)
    tail.withUnsafeMutableBufferPointer { limiter.process($0) }
    #expect(abs(tail.last! - 0.25) < 0.0001)
}

@Test func finalLimiterMatchesScalarAcrossBlockEdges() {
    let rate = 48000, recovery = 1 - exp(-1 / (0.080 * Double(rate)))
    var limiter = StereoLimiter(sampleRate: rate)
    var gain = 1.0
    var signal = [Float]()
    for i in 0..<(3 * rate) {
        signal.append(i == 27 ? -4 : 0.4375)
        signal.append(i == 12 ? -0.0 : -0.25)
    }
    for value: Float in [Float(0.999).nextDown, 0.999, -0.999, Float(0.999).nextUp, .nan, -.infinity, 11] {
        signal.append(contentsOf: repeatElement(0.4375, count: 32))
        signal += [0.8125, value]
    }
    var expected = signal
    for i in stride(from: 0, to: expected.count, by: 2) {
        let l = expected[i], r = expected[i + 1]
        guard l.isFinite && r.isFinite else {
            expected[i] = 0
            expected[i + 1] = 0
            continue
        }
        let peak = Double(max(abs(l), abs(r)))
        gain += (1 - gain) * recovery
        if gain * peak > 0.999 { gain = 0.999 / peak }
        expected[i] *= Float(gain)
        expected[i + 1] *= Float(gain)
    }
    signal.withUnsafeMutableBufferPointer { samples in
        var i = 0
        while i < samples.count {
            for size in [1, 7, 8, 9, 31, 64, 129, 256, 1024] where i < samples.count {
                let end = min(samples.count, i + 2 * size)
                limiter.process(UnsafeMutableBufferPointer(rebasing: samples[i..<end]))
                i = end
            }
        }
    }
    let identical = zip(expected, signal).allSatisfy { $0.bitPattern == $1.bitPattern }
    #expect(identical)

    for lane in 0..<32 {
        var resting = StereoLimiter(sampleRate: rate)
        var input = [Float](repeating: -0.25, count: 36)
        input[lane + 2] = lane.isMultiple(of: 2) ? .nan : .infinity
        var reference = input
        let pair = (lane & ~1) + 2
        reference[pair] = 0
        reference[pair + 1] = 0
        input.withUnsafeMutableBufferPointer { samples in
            resting.process(UnsafeMutableBufferPointer(rebasing: samples[2..<34]))
        }
        #expect(input == reference)
    }
}
