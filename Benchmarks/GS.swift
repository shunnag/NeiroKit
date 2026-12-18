// SPDX-License-Identifier: MIT
// Timestamped live input for all SC-88Pro insertion programs. No device I/O.
import Darwin
import Foundation
import NeiroCore

private func check(_ ok: Bool, _ message: StaticString) {
    if !ok {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

private func threadNS() -> UInt64 {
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
    check(result == KERN_SUCCESS, "Thread CPU time unavailable")
    let user = info.user_time, system = info.system_time
    return (UInt64(user.seconds) + UInt64(system.seconds)) * 1_000_000_000
        + UInt64(user.microseconds + system.microseconds) * 1_000
    #else
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    #endif
}

private struct Event {
    let time: UInt64
    let status, a, b: UInt8
}

private enum Mixer: String, CaseIterable {
    case held, pan, sends, combined, spread
    var keys: Int { self == .combined ? 8 : 32 }
}

private struct Timeline {
    let events: [Event]
    let blocks: [(time: UInt64, end: Int)]
    let microsecondsPerTick: Double

    let mixer: Mixer?

    init(rate: Int, frames: Int, seconds: Int, mixer: Mixer? = nil) {
        self.mixer = mixer
        var base = mach_timebase_info_data_t()
        check(mach_timebase_info(&base) == KERN_SUCCESS, "Clock conversion unavailable")
        let scale = Double(base.numer) / Double(base.denom)
        microsecondsPerTick = scale * 0.001
        func tick(_ frame: Int) -> UInt64 {
            1_000_000_000 + UInt64((Double(frame) * 1e9 / (Double(rate) * scale)).rounded())
        }
        var queue = [Event]()
        let total = rate * seconds, beat = rate / 3
        func add(_ frame: Int, _ status: UInt8, _ a: UInt8, _ b: UInt8) {
            if frame < total { queue.append(Event(time: tick(frame), status: status, a: a, b: b)) }
        }
        if let mixer {
            // Repeat a playable chord. Compare simultaneous messages and
            // the same controls at different sample offsets. The small
            // chord at 200 Hz represents a lighter automation stream.
            for start in stride(from: 0, to: total, by: rate) {
                for i in 0..<mixer.keys {
                    let key = UInt8(42 + i)
                    add(start, 0x90, key, 115)
                    add(start + 9 * rate / 10, 0x80, key, 0)
                }
            }
            let step = rate / (mixer == .combined ? 200 : 1000)
            for t in stride(from: 0, to: total, by: step) where mixer != .held {
                let n = t / step
                let offset = mixer == .spread ? step / 4 : 0
                if mixer != .sends { add(t, 0xb0, 10, UInt8(n % 128)) }
                if mixer != .pan {
                    add(t + offset, 0xb0, 91, UInt8(127 - n % 128))
                    add(t + 2 * offset, 0xb0, 93, UInt8(n % 80))
                    add(t + 3 * offset, 0xb0, 94, UInt8(n % 64))
                }
            }
        } else {
            for start in stride(from: 0, to: total, by: beat) {
                let n = start / beat
                add(start, 0xb0, 64, n % 3 == 2 ? 0 : 127)
                for i in 0..<8 {
                    let key = UInt8(43 + n % 8 + 4 * i)
                    add(start, 0x90, key, 115)
                    add(start + beat * 4 / 5, 0x80, key, 0)
                }
            }
            for t in stride(from: 0, to: total, by: rate / 200) {
                let i = t / (rate / 200)
                add(t, 0xe0, UInt8(i % 128), UInt8(60 + i % 8))
                // Use the breath controller to isolate the insertion from
                // profile-specific changes to the modulation wheel depth.
                add(t, 0xb0, 2, UInt8(i % 80))
                add(t + 9, 0xb0, 11, UInt8(64 + i % 64))
            }
        }
        queue.sort { $0.time < $1.time }
        events = queue
        var end = 0
        blocks = stride(from: 0, to: total, by: frames).map { start in
            let limit = tick(start + frames)
            while end < queue.count && queue[end].time < limit { end += 1 }
            return (tick(start), end)
        }
    }
}

private func measure(_ live: OpaquePointer, _ program: Int, _ line: Timeline, rate: Int, frames: Int) {
    let count = line.blocks.count
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    defer { left.deallocate(); right.deallocate() }
    func dt1(_ data: [UInt8]) {
        let checksum = (0 &- data.reduce(0, &+)) & 127
        let message: [UInt8] = [0xf0, 0x41, 0x10, 0x42, 0x12] + data + [checksum, 0xf7]
        check(neiro_live_send_sysex(live, 0, message, message.count, 0) != 0, "GS setup failed")
    }
    func reset() {
        neiro_live_panic(live)
        // Pin the system returns before comparing insertions. A bank
        // can send to chorus even when CC93 is zero.
        dt1([0x40, 1, 0x3b, 8])
        dt1([0x40, 1, 0x3c, 80])
        dt1([0x40, 1, 0x3d, 3])
        dt1([0x40, 1, 0x3e, 19])
        dt1([0x40, 1, 0x59, 80])
        dt1([0x40, 0x41, 0x22, 1])
        dt1([0x40, 3, 0, UInt8(program >> 8), UInt8(program & 127)])
        dt1([0x40, 3, 0x1b, 2])
        dt1([0x40, 3, 0x1c, 80])
        neiro_live_render_planar(live, left, right, frames, 0)
    }
    var index = 0
    @inline(__always)
    func render(_ i: Int) {
        let block = line.blocks[i]
        while index < block.end {
            let m = line.events[index]
            check(neiro_live_send(live, 0, m.status, m.a, m.b, m.time) != 0, "MIDI queue overflow")
            index += 1
        }
        neiro_live_render_planar(live, left, right, frames, block.time)
    }
    var times = [Double](repeating: 0, count: count)
    var hash: UInt64 = 14695981039346656037
    var onset = -1
    reset()
    for i in 0..<count {
        let t = mach_absolute_time()
        render(i)
        times[i] = Double(mach_absolute_time() - t) * line.microsecondsPerTick
        for j in 0..<frames {
            let x = left[j], y = right[j]
            check(x.isFinite && y.isFinite, "Non-finite output")
            if onset < 0 && max(abs(x), abs(y)) >= 1e-6 { onset = i * frames + j }
            hash = (hash ^ UInt64(x.bitPattern)) &* 1099511628211
            hash = (hash ^ UInt64(y.bitPattern)) &* 1099511628211
        }
    }
    check(onset >= 0, "No audible output. Use a melodic bank 0, program 0.")
    check(index == line.events.count && neiro_live_overruns(live) == 0, "Incomplete first pass")
    // Measure a second, identical performance without the cost of hashing
    // samples or taking timestamps between individual buffers.
    reset()
    index = 0
    let start = threadNS()
    for i in 0..<count { render(i) }
    let stop = threadNS()
    check(stop >= start && stop != 0, "Invalid thread clock")
    check(index == line.events.count && neiro_live_overruns(live) == 0, "Incomplete second pass")
    let cpu = Double(stop - start) * 0.001 / Double(count)
    let budget = Double(frames) * 1e6 / Double(rate)
    times.sort()
    let late = times.count { $0 > budget }
    func cost(_ p: Double) -> Double { times[Int(ceil(p * Double(count))) - 1] }
    let label = line.mixer.map { "mix-" + $0.rawValue } ?? String(format: "gs-%04x", program)
    print(String(format: "%d,%d,%@,%d,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%016llx",
                 rate, frames, label, count, index, onset, cpu, 100 * cpu / budget,
                 cost(0.5), cost(0.99), cost(1), late, hash))
}

@main private struct GS {
    static func main() {
        let args = CommandLine.arguments
        let mixing = args.count == 5 && args[4] == "--mixer"
        guard args.count == 4 || mixing, let frames = Int(args[2]), (1...4096).contains(frames),
              let seconds = Int(args[3]), (1...60).contains(seconds) else { exit(2) }
        let source = neiro_bank_open_ex(args[1], NEIRO_BANK_MAPPED.rawValue, nil)
        check(source != nil, "Cannot open SF2")
        var piano = NeiroPresetAddress()
        let bank = neiro_bank_prepare(source, &piano, 1, 256 << 20, nil)
        neiro_bank_free(source)
        check(bank != nil, "Cannot prepare piano at 0:0 within 256 MiB")
        defer { neiro_bank_free(bank) }
        let groups = [0...0, 0x100...0x103, 0x110...0x111, 0x120...0x126, 0x130...0x131,
                      0x140...0x144, 0x150...0x157, 0x160...0x161, 0x170...0x173,
                      0x200...0x20b, 0x300...0x300, 0x400...0x406, 0x500...0x500, 0x1100...0x1108]
        print("rate,frames,case,blocks,events,onset_frame,cpu_us,core_pct,p50_us,p99_us,max_us,late,pcm_hash")
        for rate in [48000, 96000] {
            let synth = neiro_synth_create(bank, Double(rate), 64)
            check(synth != nil, "Cannot initialize synthesizer")
            check(neiro_synth_configure(synth, NEIRO_SC88_PRO.rawValue, 0, nil, 0) != 0, "GS unavailable")
            guard let live = neiro_live_create_ex(synth, nil, NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue, nil) else {
                neiro_synth_free(synth)
                check(false, "Cannot create live instrument")
                return
            }
            defer { neiro_live_free(live) }
            if mixing {
                for kind in Mixer.allCases {
                    let line = Timeline(rate: rate, frames: frames, seconds: seconds, mixer: kind)
                    measure(live, 0, line, rate: rate, frames: frames)
                }
            } else {
                let line = Timeline(rate: rate, frames: frames, seconds: seconds)
                for kind in groups.joined() { measure(live, kind, line, rate: rate, frames: frames) }
            }
        }
    }
}
