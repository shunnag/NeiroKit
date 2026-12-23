// SPDX-License-Identifier: MIT
// Replacement cost at the configured voice limit. Use the same note stream
// for an immediate host and a live input queue. Clock and hash are separate.
import Darwin
import Foundation
import NeiroCore

private func check(_ ok: Bool, _ detail: StaticString) {
    if !ok {
        FileHandle.standardError.write(Data("\(detail)\n".utf8))
        exit(1)
    }
}

private enum Load: String {
    case held, tails, parts, split, xg, gs, mixed
    case layered, detuned, staggered
    var profile: NeiroProfile {
        switch self {
        case .xg, .mixed: NEIRO_XG
        case .gs: NEIRO_SC55
        default: NEIRO_AUTO
        }
    }
    var layers: Bool { self == .layered || self == .detuned || self == .staggered }
    var spread: Bool { self == .parts || self == .split || self == .mixed || layers }
    func channels(_ voices: Int) -> [Int] {
        if self == .xg || self == .gs {
            // A key repeated in the attack delay would choke an earlier
            // strike. Use a new melodic part for each extra 64 keys.
            return Array((0..<32).filter { $0 % 16 != 9 }.prefix((voices + 63) / 64))
        }
        guard spread else { return [0] }
        return (0..<(self == .parts ? 16 : 32)).filter { $0 % 16 != 9 }
    }
}
private struct ReplacementMessage {
    let port: UInt32, status, key, value: UInt8
    init(_ part: Int, _ type: UInt8, _ number: Int, _ amount: UInt8) {
        port = UInt32(part >> 4)
        status = type | UInt8(part & 15)
        key = UInt8(number)
        value = amount
    }
    @inline(__always)
    func post(_ synth: OpaquePointer, _ live: OpaquePointer?) {
        if let live {
            check(neiro_live_send(live, port, status, key, value, 0) == 1, "Queue rejected an event")
        } else {
            check(neiro_synth_send_channel(synth, port, status, key, value) == 1, "Rejected input")
        }
    }
}

private func measure(_ bank: OpaquePointer, _ load: Load, _ queued: Bool, _ rate: Int, _ frames: Int, _ voices: Int,
                     _ count: Int, _ trials: Int, _ trace: Bool, _ micros: Double) {
    let channels = load.channels(voices)
    let pcm = UnsafeMutablePointer<Float>.allocate(capacity: 2 * frames)
    defer { pcm.deallocate() }
    guard let synth = neiro_synth_create(bank, Double(rate), UInt32(voices)) else {
        check(false, "Cannot initialize the synthesizer")
        return
    }
    check(neiro_synth_configure(synth, load.profile.rawValue, 0, nil, 0) != 0, "Unsupported preset")
    let live: OpaquePointer?
    if queued {
        live = neiro_live_create_ex(synth, nil, NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue, nil)
        check(live != nil, "Live setup failed")
    } else {
        live = nil
    }
    defer {
        if let live { neiro_live_free(live) }
        else { neiro_synth_free(synth) }
    }

    @inline(__always)
    func render() {
        if let live { neiro_live_render_planar(live, pcm, pcm + frames, frames, 0) }
        else { neiro_synth_render_planar(synth, pcm, pcm + frames, frames) }
    }

    for channel in channels {
        if load.layers {
            // The three cases have identical controller settings. Parts
            // can share a source sample without sharing gain or history.
            ReplacementMessage(channel, 0xb0, 7, UInt8(47 + channel * 2)).post(synth, live)
            ReplacementMessage(channel, 0xb0, 10, UInt8(2 + channel * 4)).post(synth, live)
            ReplacementMessage(channel, 0xb0, 74, UInt8(32 + channel * 2)).post(synth, live)
            if load == .detuned {
                ReplacementMessage(channel, 0xe0, 0, UInt8(33 + channel * 2)).post(synth, live)
            }
        }
        ReplacementMessage(channel, 0xb0, 91, 0).post(synth, live)
        ReplacementMessage(channel, 0xb0, 93, 0).post(synth, live)
    }
    render()

    // A 0:0 preset spanning the ordinary piano range is required.
    // Draw the previous chord at a lower velocity, with a deterministic
    // key and port layout. Each layer occupies its own slot.
    let previous = (0..<voices).map { i -> ReplacementMessage in
        if load == .xg || load == .gs {
            return ReplacementMessage(channels[i / 64], 0x90, 36 + i % 64, 94)
        }
        return ReplacementMessage(channels[i % channels.count], 0x90, 36 + (i / channels.count) % 64, 94)
    }
    let clear = channels.map { ReplacementMessage($0, 0xb0, 120, 0) }
    let lift = channels.map { ReplacementMessage($0, 0xb0, 123, 0) }
    let hits = (0..<count).map { i -> ReplacementMessage in
        let part = load == .split ? channels[(i * 7) % channels.count] : 0
        return ReplacementMessage(part, 0x90, 69 - count / 2 + i, 115)
    }
    var total = [Double](repeating: 0, count: trials)
    var send = total
    var sumCPU = 0.0
    var peakCPU = 0.0
    var late = 0, lateCPU = 0, both = 0
    let seed: UInt64 = 14695981039346656037
    var h = seed
    let budget = Double(frames) * 1_000_000 / Double(rate)
    let preroll = (rate / 500 + frames - 1) / frames
    var audible = false

    // Check two blocks outside the timing interval. A new layer can be
    // silent through the first block, especially without delay trimming.
    func fingerprint(_ initial: UInt64) -> UInt64 {
        var hash = initial
        for block in 0...1 {
            if block == 1 { for _ in 0..<preroll { render() } }
            for i in 0..<(frames * 2) {
                let value = pcm[i]
                check(value.isFinite, "Invalid PCM")
                if value != 0 { audible = true }
                hash = (hash ^ UInt64(value.bitPattern)) &* 1099511628211
            }
        }
        return hash
    }

    var control: UInt64 = 0
    for trial in -10..<trials {
        for e in clear { e.post(synth, live) }
        render()
        if load == .staggered {
            // Three starts one block apart. Keep the usual preroll and
            // the new attacks outside this setup loop.
            for group in 0..<3 {
                for (i, e) in previous.enumerated() where (i % channels.count) / 10 == group {
                    e.post(synth, live)
                }
                if group < 2 { render() }
            }
        } else {
            for e in previous { e.post(synth, live) }
        }
        for _ in 0..<preroll { render() }
        if load == .tails {
            for e in lift { e.post(synth, live) }
            render()
        }
        if !queued {
            let active = neiro_synth_active_voices(synth)
            if active != voices {
                let detail = "Expected \(voices) voices for \(load.rawValue), got \(active)\n"
                FileHandle.standardError.write(Data(detail.utf8))
                exit(1)
            }
        }
        // Run the same chord twice without the additional keys. The
        // check also detects a bank that leaves all new attacks silent.
        if trial < -8 {
            render()
            let current = fingerprint(seed)
            if trial == -9 { check(current == control, "Unstable control without the added keys") }
            control = current
            // A stereo preset can replace all 64 voices with 32 keys.
            // Include the backing chord once in these three new cases
            // so its pitch and onset differences are still checked.
            if load.layers && trial == -9 { h = control }
            audible = false
            continue
        }
        let begin = trace ? threadNS() : 0
        let t = mach_absolute_time()
        for e in hits { e.post(synth, live) }
        let m = mach_absolute_time()
        render()
        let u = mach_absolute_time()
        let end = trace ? threadNS() : 0
        if trial == -8 {
            check(fingerprint(seed) != control, "The added keys produced no change in the checked blocks")
            audible = false
        }
        guard trial >= 0 else { continue }
        let wall = Double(u - t) * micros
        total[trial] = wall
        send[trial] = Double(m - t) * micros
        let cpu = Double(end - begin) * 0.001
        sumCPU += cpu
        peakCPU = max(peakCPU, cpu)
        if wall > budget { late += 1 }
        if cpu > budget {
            lateCPU += 1
            if wall > budget { both += 1 }
        }
        h = fingerprint(h)
    }
    check(audible, "Unexpected silence")
    if let live { check(neiro_live_overruns(live) == 0, "Dropped input") }
    total.sort()
    send.sort()
    let p = (trials * 99 + 99) / 100 - 1
    let kind = queued ? "live" : "host"
    let a = "\(rate),\(frames),\(voices),\(count),\(load.rawValue),\(kind),\(trace ? 1 : 0),\(trials)"
    print(a + String(format: ",%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%.5f,%d,%d,%d,%016llx",
                     send[(trials - 1)/2], send[p], total[(trials - 1)/2], total[p], total.last!,
                     sumCPU / Double(trials), peakCPU, late, lateCPU, both, h))
}

@main private enum Replacement {
    static func main() {
        let a = CommandLine.arguments
        guard a.count == 9, let rate = Int(a[2]), [48_000, 96_000].contains(rate),
              let frames = Int(a[3]), [16, 32, 64].contains(frames),
              let trials = Int(a[4]), (1...5000).contains(trials), ["wall", "trace"].contains(a[5]) else {
            FileHandle.standardError.write(Data("Usage: Replacement bank.sf2 rate frames trials wall|trace capacities keys cases\n".utf8))
            exit(2)
        }
        let capacities = a[6].components(separatedBy: ",").map { x -> Int in
            guard let n = Int(x), (1...1024).contains(n) else { exit(2) }
            return n
        }
        let keys = a[7].components(separatedBy: ",").map { x -> Int in
            guard let n = Int(x), (1...48).contains(n) else { exit(2) }
            return n
        }
        let cases = a[8].components(separatedBy: ",").map { x -> Load in
            guard let l = Load(rawValue: x) else { exit(2) }
            return l
        }
        var base = mach_timebase_info_data_t()
        check(mach_timebase_info(&base) == KERN_SUCCESS && base.denom != 0, "Clock unavailable")
        let micros = Double(base.numer) / Double(base.denom) * 0.001
        guard let input = neiro_bank_open_ex(a[1], NEIRO_BANK_MAPPED.rawValue, nil) else {
            check(false, "Cannot open the SoundFont")
            return
        }
        var piano = NeiroPresetAddress()
        let prepared = neiro_bank_prepare(input, &piano, 1, 256 << 20, nil)
        neiro_bank_free(input)
        guard let bank = prepared else {
            check(false, "Cannot prepare bank 0, program 0 within 256 MiB")
            return
        }
        defer { neiro_bank_free(bank) }
        print("rate,frames,voices,keys,load,kind,trace,trials,send50,send99,p50,p99,peak,cpuMean,cpuPeak,late,lateCPU,both,pcm")
        for v in capacities {
            for k in keys {
                for load in cases {
                    for queued in [false,true] {
                        measure(bank, load, queued, rate, frames, v, k, trials, a[5] == "trace", micros)
                    }
                }
            }
        }
    }
}
