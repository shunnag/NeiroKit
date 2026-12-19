// SPDX-License-Identifier: MIT
import Darwin
import Foundation

@inline(__always)
func threadNS() -> UInt64 {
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
    guard result == KERN_SUCCESS else {
        FileHandle.standardError.write(Data("Thread CPU time unavailable\n".utf8))
        exit(1)
    }
    let user = info.user_time, system = info.system_time
    return (UInt64(user.seconds) + UInt64(system.seconds)) * 1_000_000_000
        + UInt64(user.microseconds + system.microseconds) * 1_000
    #else
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    #endif
}

// Sample the thread clock outside the timed render. Keep only the worst
// interval and late-block counts, regardless of the duration of the test.
struct CPUTrace {
    static let header = ",worst_frame,worst_cpu_us,late_both,max_late_cpu_us"

    private var longest = -1.0, worstCPU = 0.0, maxLateCPU = 0.0
    private var worstFrame = 0, lateBoth = 0

    mutating func record(frame: Int, elapsed: Double, cpu: Double, budget: Double) {
        if elapsed > longest {
            longest = elapsed
            worstFrame = frame
            worstCPU = cpu
        }
        if elapsed > budget {
            maxLateCPU = max(maxLateCPU, cpu)
            if cpu > budget { lateBoth += 1 }
        }
    }

    var columns: String {
        String(format: ",%d,%.4f,%d,%.4f", worstFrame, worstCPU, lateBoth, maxLateCPU)
    }
}
