// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
@testable import NeiroKit
import Testing

@Test func refillDoesNotWaitForDevicePresentation() {
    let block = PlaybackTiming.frames
    // A short song, a full last buffer, and a partial one after several refills.
    for total in [1, block, block * 5, block * 11 + 17] {
        var end = 0, drains = 0
        while end < total {
            end = min(end + block, total)
            let callback = PlaybackTiming.completion(end: end, total: total)
            if callback == .dataPlayedBack { drains += 1 }
            #expect(callback == (end == total ? .dataPlayedBack : .dataRendered))
        }
        #expect(drains == 1)
    }
}

@Test func delayedRoutesCanRenderContinuously() {
    // Five 2,048-frame buffers at 48 kHz. On a 160 ms route, waiting for
    // presentation leaves at most one 512-frame I/O cycle for a refill.
    let block = PlaybackTiming.frames
    let depth = PlaybackTiming.depth
    let total = block * 60 + 7
    for delay in [0, 480, 7_680, 12_000, 24_000] {
        var through = depth * block
        for end in stride(from: block, to: total, by: block) {
            let callback = PlaybackTiming.completion(end: end, total: total)
            if through < total {
                let delivered = end + (callback == .dataPlayedBack ? delay : 0)
                // Allow two I/O cycles for wake-up and synthesis.
                #expect(delivered + 1024 <= through)
                through = min(total, through + block)
            }
        }
        #expect(through == total)
        #expect(PlaybackTiming.completion(end: total, total: total) == .dataPlayedBack)
    }
}

@Test func playbackDisplayAccountsForQueuedDeviceAudio() {
    func time(_ end: Int, _ latency: Double) -> Double {
        PlaybackTiming.position(end: end, rate: 48_000, latency: latency)
    }
    #expect(time(2048, 0.160) == 0)
    #expect(abs(time(9600, 0.160) - 0.040) < 1e-10)
    #expect(time(9600, 0) == 0.2)
    #expect(time(9600, -.infinity) == 0.2)
    #expect(time(9600, .nan) == 0.2)
    #expect(time(9600, -0.5) == 0.2)
}
