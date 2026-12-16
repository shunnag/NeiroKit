// SPDX-License-Identifier: MIT
@testable import NeiroKit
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
