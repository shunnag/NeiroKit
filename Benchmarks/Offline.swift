// SPDX-License-Identifier: MIT
// Device-free measurements against the public C ABI. Reuse the same Swift
// driver when comparing two library revisions. No sample data is written.
import Darwin
import Foundation
import NeiroCore

private func errorLine(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func fail(_ message: String) -> Never {
    errorLine(message)
    exit(1)
}

private struct TimerScale {
    let numerator: Double, denominator: Double
    init() {
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS else { fail("Host time unavailable") }
        numerator = Double(base.numer)
        denominator = Double(base.denom)
    }
    func elapsed(_ start: UInt64) -> Double {
        Double(mach_absolute_time() - start) * numerator / (denominator * 1_000)
    }
}

private struct AudioHash {
    private(set) var value: UInt64 = 14695981039346656037
    private(set) var peak: Float = 0
    mutating func add(_ audio: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            let x = audio[i]
            guard x.isFinite else { fail("Non-finite sample") }
            peak = max(peak, abs(x))
            value = (value ^ UInt64(x.bitPattern)) &* 1099511628211
        }
    }
}

private func prepare(_ source: OpaquePointer, _ preset: NeiroPresetAddress) -> OpaquePointer {
    var preset = preset
    guard let bank = neiro_bank_prepare(source, &preset, 1, 256 << 20, nil) else {
        fail("Cannot prepare \(preset.bank)/\(preset.program) within 256 MiB")
    }
    return bank
}

private func makeSynth(_ bank: OpaquePointer, _ rate: Int, _ voices: UInt32) -> OpaquePointer {
    guard let s = neiro_synth_create(bank, Double(rate), voices) else { fail("Cannot create synthesizer") }
    return s
}

private func render(_ s: OpaquePointer, _ frames: Int, _ seconds: Int, _ clock: TimerScale) {
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    defer { left.deallocate(); right.deallocate() }
    let count = 48_000 * seconds / frames
    let budget = Double(frames) * 1e6 / 48_000
    print("frames,keys,voices,blocks,first_us,p50_us,p95_us,p99_us,max_us,load_pct,late,peak,pcm_hash")
    for keys in [0, 1, 8, 16, 32, 64] {
        neiro_synth_reset(s)
        for channel in UInt8(0)..<8 {
            neiro_synth_send(s, [0xb0 | channel, 91, 50, 93, 20, 1, 39], 7)
        }
        // Build the chord before starting the clock. Sending it and
        // rendering the first block are timed together.
        var chord = [UInt8]()
        for i in 0..<keys { chord += [0x90 | UInt8(i % 8), 36 + UInt8(i), 100] }
        var times = [Double](repeating: 0, count: count)
        var hash = AudioHash()
        let begin = mach_absolute_time()
        chord.withUnsafeBufferPointer { notes in
            for i in 0..<keys { neiro_synth_send(s, notes.baseAddress! + 3 * i, 3) }
        }
        neiro_synth_render_planar(s, left, right, frames)
        let first = clock.elapsed(begin)
        let voices = neiro_synth_active_voices(s)
        hash.add(left, count: frames)
        hash.add(right, count: frames)
        for i in times.indices {
            let start = mach_absolute_time()
            neiro_synth_render_planar(s, left, right, frames)
            times[i] = clock.elapsed(start)
            hash.add(left, count: frames)
            hash.add(right, count: frames)
        }
        times.sort()
        let load = 100 * times.reduce(0, +) / (Double(count) * budget)
        let late = times.count { $0 > budget }
        print(String(format: "%d,%d,%d,%d,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%d,%.6f,%016llx",
                     frames, keys, voices, count, first, times[count / 2], times[count * 95 / 100],
                     times[count * 99 / 100], times[count - 1], load, late, hash.peak, hash.value))
    }
}

private func presets(_ source: OpaquePointer, prepared: Bool, _ clock: TimerScale) {
    let count = neiro_bank_preset_count(source)
    let mapped = prepared ? nil : makeSynth(source, 48_000, 64)
    let pcm = UnsafeMutablePointer<Float>.allocate(capacity: 256)
    defer {
        if let mapped { neiro_synth_free(mapped) }
        pcm.deallocate()
    }
    var times: [Double] = [], largest = 0
    var hash = AudioHash()
    let sizes = [32, 64, 128, 49]
    for i in 0..<count {
        var bank: UInt16 = 0, program: UInt16 = 0
        guard neiro_bank_preset(source, i, &bank, &program) != nil else { fail("Preset lookup failed") }
        let s: OpaquePointer
        if let mapped {
            s = mapped
        } else {
            let start = mach_absolute_time()
            let ready = prepare(source, NeiroPresetAddress(bank: bank, program: program))
            times.append(clock.elapsed(start) * 0.001)
            largest = max(largest, neiro_bank_prepared_bytes(ready))
            s = makeSynth(ready, 48_000, 64)
            neiro_bank_free(ready)
        }
        defer { if prepared { neiro_synth_free(s) } }
        neiro_synth_reset(s)
        guard neiro_synth_select(s, 0, UInt32(bank), UInt32(program)) != 0 else {
            fail("Cannot select \(bank)/\(program)")
        }
        for block in 0..<56 {
            if block % 8 == 0 {
                let key = UInt8((bank == 128 ? 35 : 48) + block / 2)
                neiro_synth_send(s, [0x90, key, UInt8(29 + 2 * block)], 3)
            }
            if block == 12 || block == 34 {
                let edits: [UInt8] = [0xb0, 1, 63, 7, 99, 10, 72, 11, 117, 91, 70, 93, 32,
                                      0xd0, 25, 0xe0, 1, block == 12 ? 74 : 64]
                neiro_synth_send(s, edits, edits.count)
            }
            if block == 50 { neiro_synth_release_notes(s) }
            let frames = sizes[block % sizes.count]
            neiro_synth_render(s, pcm, frames)
            hash.add(pcm, count: 2 * frames)
        }
    }
    if !times.isEmpty {
        times.sort()
        errorLine(String(format: "Prepare p50 %.3f ms, p99 %.3f ms, max PCM %d bytes",
                         times[count / 2], times[count * 99 / 100], largest))
    }
    print(String(format: "%d presets, combined PCM hash %016llx", count, hash.value))
}

private func controllers(_ live: OpaquePointer, _ clock: TimerScale, traceCPU: Bool) {
    let rate = 96_000, frames = 64, count = 3_000
    let budget = 1e6 * Double(frames) / Double(rate)
    let pcm = UnsafeMutablePointer<Float>.allocate(capacity: 2 * frames)
    defer { pcm.deallocate() }
    func stamp(_ frame: Int) -> UInt64 {
        let ticks = Double(frame) * 1e9 * clock.denominator / (Double(rate) * clock.numerator)
        return 1_000_000 + UInt64(ticks.rounded())
    }
    func send(_ status: UInt8, _ a: UInt8, _ b: UInt8, _ tick: UInt64) {
        if neiro_live_send(live, 0, status, a, b, tick) == 0 { fail("Input rejected") }
    }
    print("keys,events,p50_us,p99_us,max_us,load_pct,late,overruns,pcm_hash" + (traceCPU ? CPUTrace.header : ""))
    for keys in [16, 64] {
        for events in [0, 1, 4, 16, 256, -4] {
            neiro_live_panic(live)
            for key in 0..<keys { send(0x90, UInt8(32 + key), 115, 0) }
            neiro_live_render(live, pcm, frames, stamp(0))
            var times = [Double](repeating: 0, count: count)
            var trace = CPUTrace()
            var hash = AudioHash()
            for i in times.indices {
                let first = (i + 1) * frames
                for j in 0..<abs(events) {
                    // Positive loads are coincident. Negative loads use
                    // distinct frame offsets with the same control values.
                    let t = stamp(first + (events < 0 ? j * frames / -events : 0))
                    switch j % 4 {
                    case 0: send(0xe0, UInt8(i & 127), UInt8(32 + (i + j) % 64), t)
                    case 1: send(0xd0, UInt8((i + j) % 128), 0, t)
                    case 2: send(0xb0, 1, UInt8((i + j) % 128), t)
                    default: send(0xb0, 11, UInt8(32 + (i + j) % 96), t)
                    }
                }
                if i % 50 == 0 { send(0xb0, 64, i % 100 == 0 ? 0 : 127, stamp(first + 7)) }
                let before = traceCPU ? threadNS() : 0
                let start = mach_absolute_time()
                neiro_live_render(live, pcm, frames, stamp(first))
                times[i] = clock.elapsed(start)
                if traceCPU {
                    let after = threadNS()
                    guard after >= before && after != 0 else { fail("Invalid thread clock") }
                    trace.record(frame: first, elapsed: times[i],
                                 cpu: Double(after - before) * 0.001, budget: budget)
                }
                hash.add(pcm, count: 2 * frames)
            }
            times.sort()
            let late = times.count { $0 > budget }
            let load = 100 * times.reduce(0, +) / (budget * Double(count))
            let lost = neiro_live_overruns(live)
            print(String(format: "%d,%d,%.2f,%.2f,%.2f,%.2f,%d,%llu,%016llx",
                         keys, events, times[count / 2], times[count * 99 / 100], times[count - 1],
                         load, late, lost, hash.value) + (traceCPU ? trace.columns : ""))
            guard lost == 0 else { fail("MIDI queue overflow") }
        }
    }
}

@main private struct Offline {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3 else { exit(2) }
        let clock = TimerScale()
        guard let source = neiro_bank_open(args[1], nil, 0) else { fail("Cannot open SF2") }
        defer { neiro_bank_free(source) }
        switch args[2] {
        case "presets", "prepared-presets":
            guard args.count == 3 else { exit(2) }
            presets(source, prepared: args[2] == "prepared-presets", clock)
        case "controllers":
            let traceCPU = args.count == 4 && args[3] == "--trace-cpu"
            guard args.count == 3 || traceCPU else { exit(2) }
            var piano = NeiroPresetAddress()
            let ready = prepare(source, piano)
            let s = makeSynth(ready, 96_000, 128)
            neiro_bank_free(ready)
            guard let live = neiro_live_create(s, &piano, nil) else {
                neiro_synth_free(s)
                fail("Cannot create live instrument")
            }
            defer { neiro_live_free(live) }
            controllers(live, clock, traceCPU: traceCPU)
        case "mapped", "prepared":
            guard args.count == 5, let frames = Int(args[3]), (1...4096).contains(frames),
                  let seconds = Int(args[4]), (1...60).contains(seconds) else { exit(2) }
            let s: OpaquePointer
            if args[2] == "prepared" {
                let start = mach_absolute_time()
                let bank = prepare(source, NeiroPresetAddress())
                errorLine(String(format: "Prepared 0/0 in %.2f ms (%d bytes)",
                                 clock.elapsed(start) * 0.001, neiro_bank_prepared_bytes(bank)))
                s = makeSynth(bank, 48_000, 256)
                neiro_bank_free(bank)
            } else {
                s = makeSynth(source, 48_000, 256)
            }
            defer { neiro_synth_free(s) }
            render(s, frames, seconds, clock)
        default: exit(2)
        }
    }
}
