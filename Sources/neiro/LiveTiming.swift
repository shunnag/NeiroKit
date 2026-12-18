// SPDX-License-Identifier: MIT
import Darwin
import Foundation
import NeiroKit

private func threadNS() throws -> UInt64 {
    #if arch(x86_64)
    // Also correct under translation, where the thread and host clocks
    // can have different timebases.
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let capacity = Int(count)
    let result = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: capacity) {
            thread_info(pthread_mach_thread_np(pthread_self()), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { throw NeiroError.output("Thread CPU time unavailable.") }
    let user = info.user_time, system = info.system_time
    return (UInt64(user.seconds) + UInt64(system.seconds)) * 1_000_000_000
        + UInt64(user.microseconds + system.microseconds) * 1_000
    #else
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    #endif
}

// Count elapsed host ticks instead of keeping an entry for each audio block.
// Sorting only the distinct durations also keeps long SMFs inexpensive to check.
private struct BlockTimes {
    let ticksPerFrame: Double
    let frames: Int
    private(set) var count = 0, late = 0, worstFrame = 0
    private(set) var longest: UInt64 = 0
    private var worstCPU: UInt64 = 0, maxLateCPU: UInt64 = 0
    private var lateBoth = 0
    private var counts: [UInt64: Int] = [:]

    init(_ input: LiveSequence, frames: Int) {
        self.ticksPerFrame = input.ticksPerFrame
        self.frames = frames
    }

    mutating func record(_ ticks: UInt64, at frame: Int, charged: UInt64, rate: Int) {
        counts[ticks, default: 0] += 1
        count += 1
        if Double(ticks) > Double(frames) * ticksPerFrame {
            late += 1
            maxLateCPU = max(maxLateCPU, charged)
            if Double(charged) * Double(rate) > Double(frames) * 1e9 { lateBoth += 1 }
        }
        if ticks > longest {
            longest = ticks
            worstFrame = frame
            worstCPU = charged
        }
    }

    func report(rate: Int, nanoseconds: UInt64, samples: Int, traceCPU: Bool) {
        let keys = counts.keys.sorted()
        let budget = Double(frames) * 1e6 / Double(rate)
        let scale = 1e6 / (Double(rate) * ticksPerFrame)
        func percentile(_ p: Double) -> Double {
            var left = Int(ceil(Double(count) * p))
            for k in keys {
                left -= counts[k]!
                if left <= 0 { return Double(k) * scale }
            }
            return Double(longest) * scale
        }
        let us = Double(nanoseconds) * 0.001
        let core = 100 * us * Double(rate) / (Double(samples) * 1e6)
        let format = { (n: Double) in String(format: "%.4f", n) }
        let trace = traceCPU
            ? " worstCpuUs=\(format(Double(worstCPU) * 0.001)) lateBoth=\(lateBoth)" +
              " maxLateCpuUs=\(format(Double(maxLateCPU) * 0.001))"
            : ""
        print("rate=\(rate) quantum=\(frames) blocks=\(count) budgetUs=\(format(budget)) " +
              "cpuUs=\(format(us / Double(count))) corePercent=\(format(core)) " +
              "p50Us=\(format(percentile(0.50))) p99Us=\(format(percentile(0.99))) " +
              "maxUs=\(format(Double(longest) * scale)) worstFrame=\(worstFrame) late=\(late)" + trace)
    }
}

extension LiveCheck {
    func measure(_ input: LiveSequence, ready: SoundFont, frames: Int, expected: UInt64,
                 messages: Int, traceCPU: Bool) throws {
        var times = BlockTimes(input, frames: frames)
        var audio = [Float](repeating: 0, count: frames * 2)
        for trace in [true, false] {
            var stream = input
            let live = try LiveInstrument(prepared: ready, sampleRate: Double(rate), polyphony: polyphony,
                                          configuration: configuration)
            var hash: UInt64 = 14695981039346656037
            // Keep the reference renderer and per-block validation out of the
            // CPU pass. Send events at the same offsets in both performances.
            var start = 0
            let begin = trace ? 0 : try threadNS()
            while start < input.total {
                let n = min(frames, input.total - start)
                // Thread-clock calls bracket the wall measurement. They never
                // run in the second pass used to report the mean CPU cost.
                let cpuStart = trace && traceCPU ? try threadNS() : 0
                let before = trace ? mach_absolute_time() : 0
                try stream.send(to: live, before: start + n)
                audio.withUnsafeMutableBufferPointer {
                    live.render(into: .init(rebasing: $0.prefix(2 * n)), at: input.stamp(start))
                }
                if trace {
                    let ticks = mach_absolute_time() - before
                    let cpuEnd = traceCPU ? try threadNS() : 0
                    guard cpuEnd >= cpuStart else { throw NeiroError.output("Invalid thread clock.") }
                    times.record(ticks, at: start, charged: cpuEnd - cpuStart, rate: rate)
                    for i in 0..<(2 * n) {
                        hash = (hash ^ UInt64(audio[i].bitPattern)) &* 1099511628211
                    }
                }
                start += n
            }
            let end = trace ? 0 : try threadNS()
            guard stream.event == messages, live.overruns == 0 else {
                throw NeiroError.output("Incomplete timed performance.")
            }
            if trace {
                guard hash == expected else { throw NeiroError.output("Fixed-size playback mismatch.") }
            } else {
                guard end > 0, end >= begin else { throw NeiroError.output("Invalid thread clock.") }
                times.report(rate: rate, nanoseconds: end - begin, samples: input.total, traceCPU: traceCPU)
            }
        }
    }
}
