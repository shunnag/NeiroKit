// SPDX-License-Identifier: MIT
// Measure the live callback that receives Note On, separately from sustain.
// No device, clock waits, audio files or memory allocation in a timed block.
import Darwin
import Foundation
import NeiroCore

private func check(_ ok: Bool, _ message: StaticString) {
    if !ok {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

private enum Load: String, CaseIterable {
    case single, chord, cluster, held, releasing
    var keys: Int { self == .single ? 1 : self == .cluster ? 32 : 8 }
    var prior: Bool { self == .held || self == .releasing }
}

private func measure(_ live: OpaquePointer, _ load: Load, rate: Int, frames: Int, trials: Int,
                     micros: Double) {
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    defer { left.deallocate(); right.deallocate() }

    @inline(__always)
    func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
        check(neiro_live_send(live, 0, status, a, b, 0) != 0, "Input rejected")
    }
    @inline(__always)
    func render() {
        neiro_live_render_planar(live, left, right, frames, 0)
    }

    let count = load.keys
    let first = 69 - count / 2
    let budget = Double(frames) * 1e6 / Double(rate)
    var durations = [Double](repeating: 0, count: trials)
    var totals = [Double](repeating: 0, count: trials)
    var hash: UInt64 = 14695981039346656037
    var onset = -1
    neiro_live_panic(live)
    send(0xb0, 91, 0)
    send(0xb0, 93, 0)
    for trial in -16..<trials {
        // Clear earlier notes outside the measured callback. Fill the
        // 64-voice instrument before timing both replacement workloads.
        send(0xb0, 120, 0)
        if load.prior {
            for key: UInt8 in 36...99 { send(0x90, key, 94) }
        }
        render()
        if load == .releasing {
            for key: UInt8 in 36...99 { send(0x80, key, 0) }
            render()
        }

        let start = mach_absolute_time()
        for i in 0..<count { send(0x90, UInt8(first + i), 115) }
        let queued = mach_absolute_time()
        render()
        let end = mach_absolute_time()
        if trial < 0 { continue }
        durations[trial] = Double(end - queued) * micros
        totals[trial] = Double(end - start) * micros

        // Hash exactly the timed callback. An onset cannot be isolated
        // over an existing chord. For the quiet cases also report delay
        // extending beyond a single callback for the last trial.
        for i in 0..<frames {
            let l = left[i], r = right[i]
            check(l.isFinite && r.isFinite, "Non-finite PCM")
            hash = (hash ^ UInt64(l.bitPattern)) &* 1099511628211
            hash = (hash ^ UInt64(r.bitPattern)) &* 1099511628211
        }
        if trial == trials - 1 && !load.prior {
            var base = 0
            while base < rate {
                for i in 0..<frames where max(abs(left[i]), abs(right[i])) >= 1e-6 {
                    onset = base + i
                    break
                }
                if onset >= 0 { break }
                base += frames
                render()
            }
            check(onset >= 0, "No piano onset within one second")
        }
    }
    check(neiro_live_overruns(live) == 0, "Lost an input event")
    let late = durations.count { $0 > budget }
    durations.sort()
    totals.sort()
    func time(_ p: Double) -> Double { durations[Int(ceil(p * Double(trials))) - 1] }
    let total99 = totals[Int(ceil(0.99 * Double(trials))) - 1]
    print(String(format: "%d,%d,%@,%d,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%016llx",
                 rate, frames, load.rawValue, trials, count, onset,
                 time(0.50), time(0.95), time(0.99), time(1), total99, late, hash))
}

@main private struct Attacks {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, let frames = Int(args[2]), (1...4096).contains(frames),
              let trials = Int(args[3]), (1...10000).contains(trials) else { exit(2) }
        var base = mach_timebase_info_data_t()
        check(mach_timebase_info(&base) == KERN_SUCCESS && base.denom != 0, "Clock unavailable")
        let micros = Double(base.numer) / Double(base.denom) * 0.001
        let input = neiro_bank_open_ex(args[1], NEIRO_BANK_MAPPED.rawValue, nil)
        check(input != nil, "Cannot open SF2")
        var piano = NeiroPresetAddress()
        let bank = neiro_bank_prepare(input, &piano, 1, 256 << 20, nil)
        neiro_bank_free(input)
        check(bank != nil, "Cannot prepare 0:0 within 256 MiB")
        defer { neiro_bank_free(bank) }
        print("rate,frames,case,trials,keys,onset_frame,p50_us,p95_us,p99_us,max_us,send_render_p99_us,late,pcm_hash")
        for rate in [48000, 96000] {
            let synth = neiro_synth_create(bank, Double(rate), 64)
            check(synth != nil, "Cannot initialize synthesizer")
            guard let live = neiro_live_create_ex(synth, &piano, NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue, nil) else {
                neiro_synth_free(synth)
                check(false, "Cannot create live instrument")
                return
            }
            defer { neiro_live_free(live) }
            for load in Load.allCases {
                measure(live, load, rate: rate, frames: frames, trials: trials, micros: micros)
            }
        }
    }
}
