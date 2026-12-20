// SPDX-License-Identifier: MIT
// Measure the live callback that receives Note On or Note Off, separately from sustain.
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

private enum Load: String {
    case single, chord, cluster, held, releasing, spread, protected
    case lift, liftChord, liftAll, liftPedal, liftMissing
    case free, one, eight, recall, replay, slide, run
    static let vl: [Load] = [.single, .free, .one, .eight, .recall, .replay, .slide, .run]
    static let releases: [Load] = [.lift, .liftChord, .liftAll, .liftPedal, .liftMissing]
    static let standard: [Load] = [.single, .chord, .cluster, .held, .releasing]
    static let saturation: [Load] = [.held, .releasing, .spread, .protected]
    var keys: Int {
        switch self {
        case .single, .lift, .recall, .replay, .slide: 1
        case .cluster: 32
        case .liftAll, .liftPedal, .liftMissing: 64
        default: 8
        }
    }
    var multi: Bool { self == .spread || self == .protected }
    var mono: Bool { self == .recall || self == .replay || self == .slide || self == .run }
    var prior: Bool { self == .held || self == .releasing || multi }

    // Use all melodic parts, skipping the default drum channel. In
    // the skewed case only part 1 has more than two notes. Triggering
    // eight notes on it must leave the other parts' minimums intact.
    func channel(_ key: UInt8) -> UInt8 {
        if !multi { return 0 }
        let i = key - 36
        let part = self == .spread ? i % 15 : (i < 14 ? i + 1 : 0)
        return part < 9 ? part : part + 1
    }
}

private func measure(_ live: OpaquePointer, _ load: Load, rate: Int, frames: Int, trials: Int,
                     micros: Double, prefix: String, reset: [UInt8]?, parts: Int) {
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

    let edited = prefix == "xg-edited-"
    let vl = prefix == "vl-"
    let count = load.keys
    let first = 69 - count / 2
    let budget = Double(frames) * 1e6 / Double(rate)
    var durations = [Double](repeating: 0, count: trials)
    var totals = [Double](repeating: 0, count: trials)
    var hash: UInt64 = 14695981039346656037
    var onset = -1
    neiro_live_panic(live)
    let lastChannel: UInt8 = load.multi ? 15 : UInt8(max(1, parts) - 1)
    for part in 0...lastChannel where part != 9 {
        send(0xb0 | part, 91, 0)
        send(0xb0 | part, 93, 0)
    }
    if vl {
        // MSB 97 permits fallback to the same basic program. Preparing
        // just 0:0 gives VL and a regular piano the same sample.
        send(0xb0, 0, 97)
        send(0xb0, 32, 112)
        send(0xc0, 0, 0)
        let boards = load == .free ? 0 : (load == .eight ? 8 : 1)
        for board in 0..<boards {
            let data: [UInt8] = [0xf0, 0x43, 0x10, 0x4c, 0x70, 0, UInt8(board), 0, 0xf7]
            let ok = data.withUnsafeBufferPointer {
                neiro_live_send_sysex(live, 0, $0.baseAddress, $0.count, 0)
            }
            check(ok != 0, "VL part assignment rejected")
        }
        if load.mono {
            send(0xb0, 126, 0)
            send(0xb0, 65, load == .slide ? 127 : 0)
            send(0xb0, 5, 32)
        }
    }
    for trial in -16..<trials {
        // Clear earlier notes outside the measured callback. Fill the
        // 64-voice instrument before timing the replacement workloads.
        for part in 0...lastChannel where part != 9 { send(0xb0 | part, 120, 0) }
        if parts > 0 {
            // Each part uses the same 64 keys. Each layer can occupy a
            // different slot. Silence and pedal setup stay outside timing.
            for part in 0...lastChannel {
                send(0xb0 | part, 64, load == .liftPedal ? 127 : 0)
                for key: UInt8 in 36...99 { send(0x90 | part, key, 94) }
            }
        } else if reset != nil {
            // Give each reset playing voices and both system sends. Any
            // leaked audio from this chord would also corrupt the onset.
            if edited {
                // Edit two keys on each of the four XG kits outside the
                // measured block. Include the receive and EQ settings.
                for setup: UInt8 in 0x30...0x33 {
                    for key: UInt8 in [32, 69] {
                        for field: UInt8 in [2, 9, 0x20, 0x21, 0x50] {
                            let n: UInt8 = field == 9 ? 1 : 69
                            let data: [UInt8] = [0xf0, 0x43, 0x10, 0x4c, setup, key, field, n, 0xf7]
                            let ok = data.withUnsafeBufferPointer {
                                neiro_live_send_sysex(live, 0, $0.baseAddress, $0.count, 0)
                            }
                            check(ok != 0, "Drum edit rejected")
                        }
                    }
                }
            }
            send(0xb0, 91, 112)
            send(0xb0, 93, 105)
            for key: UInt8 in 44...51 { send(0x90, key, 103) }
        } else if vl && load.mono {
            // Hold 60 under one or eight overlapping higher keys.
            for key: UInt8 in 60...(60 + UInt8(count)) { send(0x90, key, 94) }
        } else if vl && load != .single {
            for key: UInt8 in 48...55 { send(0x90, key, 94) }
        } else if load.prior {
            for key: UInt8 in 36...99 { send(0x90 | load.channel(key), key, 94) }
        }
        render()
        if load == .releasing {
            for key: UInt8 in 36...99 { send(0x80, key, 0) }
            render()
        }

        let start = mach_absolute_time()
        if let reset {
            if reset.isEmpty { neiro_live_panic(live) }
            else {
                let ok = reset.withUnsafeBufferPointer {
                    neiro_live_send_sysex(live, 0, $0.baseAddress, $0.count, 0)
                }
                check(ok != 0, "Reset rejected")
            }
        }
        if parts > 0 {
            // Use another channel to measure a release with no matching
            // voice, even though the keys are sounding on adjacent parts.
            let part = load == .liftMissing ? lastChannel + 1 : lastChannel
            let start: UInt8 = count == 64 ? 36 : count == 8 ? 65 : 69
            for key in start..<(start + UInt8(count)) {
                send(0x80 | part, key, 0)
            }
        } else if load == .replay {
            // Reference for recall. Attack the lower key explicitly.
            send(0x90, 60, 94)
        } else if load.mono {
            for i in 0..<count { send(0x80, UInt8(60 + count - i), 0) }
        } else {
            for i in 0..<count { send(0x90, UInt8(first + i), 115) }
        }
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
        if trial == trials - 1 && !load.prior && parts == 0 && (!vl || load == .single) {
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
                 rate, frames, prefix + load.rawValue, trials, count, onset,
                 time(0.50), time(0.95), time(0.99), time(1), total99, late, hash))
}

@main private struct Attacks {
    static func main() {
        let args = CommandLine.arguments
        let saturation = args.count == 5 && args[4] == "--saturation"
        let lifting = args.count == 5 && args[4] == "--note-off"
        let resetting = args.count == 5 && args[4] == "--reset"
        let vl = args.count == 5 && args[4] == "--vl-keys"
        guard args.count == 4 || saturation || resetting || lifting || vl,
              let frames = Int(args[2]), (1...4096).contains(frames),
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
        let profiles: [(NeiroProfile, String, [UInt8]?)]
        let loads: [Load]
        if vl {
            profiles = [(NEIRO_XG, "vl-", nil)]
            loads = Load.vl
        } else if lifting {
            profiles = [(NEIRO_AUTO, "off64-", nil), (NEIRO_AUTO, "off256-", nil)]
            loads = Load.releases
        } else if resetting {
            let gm: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 1, 0xf7]
            let gs: [UInt8] = [0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 0x7f, 0, 0x41, 0xf7]
            let xg: [UInt8] = [0xf0, 0x43, 0x10, 0x4c, 0, 0, 0x7e, 0, 0xf7]
            profiles = [(NEIRO_AUTO, "panic-", []), (NEIRO_GM, "gm-", gm),
                        (NEIRO_SC55, "sc55-", gs), (NEIRO_SC88_PRO, "pro-", gs),
                        (NEIRO_XG, "xg-", xg), (NEIRO_XG_LITE, "lite-", xg),
                        (NEIRO_XG, "xg-edited-", xg)]
            loads = [.single, .chord]
        } else if saturation {
            profiles = [(NEIRO_XG, "xg-", nil), (NEIRO_SC55, "sc55-", nil)]
            loads = Load.saturation
        } else {
            profiles = [(NEIRO_AUTO, "", nil)]
            loads = Load.standard
        }
        for rate in [48000, 96000] {
            for (profile, prefix, reset) in profiles {
                let parts = lifting ? (prefix == "off64-" ? 1 : 4) : 0
                let synth = neiro_synth_create(bank, Double(rate), UInt32(64 * max(1, parts)))
                check(synth != nil, "Cannot initialize synthesizer")
                let trim = NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue
                let live: OpaquePointer?
                if profile != NEIRO_AUTO {
                    check(neiro_synth_configure(synth, profile.rawValue, 0, nil, 0) != 0, "Cannot set profile")
                    live = neiro_live_create_ex(synth, nil, trim, nil)
                } else {
                    live = neiro_live_create_ex(synth, &piano, trim, nil)
                }
                guard let live else {
                    neiro_synth_free(synth)
                    check(false, "Cannot create live instrument")
                    return
                }
                defer { neiro_live_free(live) }
                for load in loads {
                    measure(live, load, rate: rate, frames: frames, trials: trials,
                            micros: micros, prefix: prefix, reset: reset, parts: parts)
                }
            }
        }
    }
}
