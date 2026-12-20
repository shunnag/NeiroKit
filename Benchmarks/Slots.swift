// SPDX-License-Identifier: MIT
// One channel of piano and the standard kit, using a prepared bank.
// Time the MIDI send and first render, then the next 16 blocks of sustain.
import Darwin
import Foundation
import NeiroCore

private func require(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

private enum Pattern: String, CaseIterable {
    case piano, snare, open, close, pedal, band, chord
    var held: Bool { self == .close || self == .pedal || self == .band }
}

private func measure(_ live: OpaquePointer, _ pattern: Pattern, rate: Int,
                     frames: Int, capacity: Int, trials: Int, micros: Double) {
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    defer { left.deallocate(); right.deallocate() }

    @inline(__always)
    func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
        if neiro_live_send(live, 0, status, a, b, 0) == 0 { require(false, "MIDI input rejected") }
    }
    @inline(__always)
    func render() { neiro_live_render_planar(live, left, right, frames, 0) }

    func clear() {
        neiro_live_panic(live)
        for part: UInt8 in [0, 9] {
            send(0xb0 | part, 91, 0)
            send(0xb0 | part, 93, 0)
        }
        render()
    }
    clear()
    let blocks = 16
    let budget = 1e6 * Double(frames) / Double(rate)
    var attacks = [Double](repeating: 0, count: trials)
    var inclusive = [Double](repeating: 0, count: trials)
    var cycles: UInt64 = 0
    var pcm: UInt64 = 14695981039346656037
    var peak: Float = 0
    var first = -1

    func digest(_ offset: Int) {
        for i in 0..<frames {
            let x = left[i], y = right[i]
            require(x.isFinite && y.isFinite, "Nonfinite sample")
            pcm = (pcm ^ UInt64(x.bitPattern)) &* 1099511628211
            pcm = (pcm ^ UInt64(y.bitPattern)) &* 1099511628211
            let height = max(abs(x), abs(y))
            peak = max(peak, height)
            if height > 1e-6 && first < 0 { first = offset + i }
        }
    }
    for t in -16...trials {
        // SF2 zones can still have sends at CC91 and CC93 zero.
        // Isolate the onset check even if the previous hit left a tail.
        if t == trials { clear() }
        send(0xb0, 120, 0)
        send(0xb9, 120, 0)
        if pattern == .band {
            for k: UInt8 in 56..<64 { send(0x90, k, 89) }
        }
        if pattern.held { send(0x99, 46, 105) }
        render()
        let before = mach_absolute_time()
        switch pattern {
        case .piano: send(0x90, 69, 117)
        case .snare: send(0x99, 38, 117)
        case .open: send(0x99, 46, 117)
        case .close, .band: send(0x99, 42, 117)
        case .pedal: send(0x99, 44, 117)
        case .chord: for k: UInt8 in 52..<68 { send(0x90, k, 89) }
        }
        let start = mach_absolute_time()
        render()
        let end = mach_absolute_time()
        if t == trials {
            // This final untimed pass checks 16 sustain blocks and the first
            // audible sample. Never label a previous ringing hit as onset.
            first = -1
            peak = 0
            digest(0)
            for i in 1...blocks { render(); digest(i * frames) }
            if !pattern.held && first < 0 {
                for i in (blocks + 1)...(rate / frames) {
                    render()
                    digest(i * frames)
                    if first >= 0 { break }
                }
            }
            break
        }
        if t >= 0 {
            attacks[t] = Double(end - start) * micros
            inclusive[t] = Double(end - before) * micros
            digest(0)
        }
        let cpu = threadNS()
        for _ in 0..<blocks { render() }
        let stop = threadNS()
        require(stop >= cpu && stop != 0, "Invalid thread clock")
        let ns = stop - cpu
        if t >= 0 {
            cycles += ns
            digest(frames * blocks)
        }
    }
    require(neiro_live_overruns(live) == 0, "Queue overrun")
    require(first >= 0 && peak.isFinite, "Missing attack or sustain. Supply a piano and the standard drum kit.")
    attacks.sort()
    inclusive.sort()
    let last = Int(ceil(0.99 * Double(trials))) - 1
    let late = attacks.count { $0 > budget }
    let cpu = Double(cycles) / Double(blocks * trials) / 1e3
    print(String(format: "%d,%d,%d,%@,%d,%d,%.5f,%.5f,%.5f,%.5f,%.5f,%d,%016llx",
                 rate, frames, capacity, pattern.rawValue, trials, pattern.held ? -1 : first,
                 attacks[(trials - 1) / 2], attacks[Int(ceil(0.95 * Double(trials))) - 1],
                 attacks[last], inclusive[last], cpu, late, pcm))
}

@main private enum Slots {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, let frames = Int(args[2]), (16...256).contains(frames),
              let count = Int(args[3]), (1...10000).contains(count) else { exit(2) }
        var time = mach_timebase_info_data_t()
        require(mach_timebase_info(&time) == KERN_SUCCESS && time.denom != 0, "Missing clock")
        let micros = Double(time.numer) / Double(time.denom) * 0.001
        let addresses = [NeiroPresetAddress(bank: 0, program: 0), NeiroPresetAddress(bank: 128, program: 0)]
        let source: OpaquePointer?
        if args[1].isEmpty {
            let data = TestSoundFont.data(name: "Hat group", exclusiveHats: true)
            source = data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) }
        } else {
            source = neiro_bank_open_ex(args[1], NEIRO_BANK_MAPPED.rawValue, nil)
        }
        require(source != nil, "Unable to open bank")
        let bank = neiro_bank_prepare(source, addresses, addresses.count, 256 << 20, nil)
        neiro_bank_free(source)
        require(bank != nil, "Cannot prepare 0:0 and 128:0 within 256 MiB")
        defer { neiro_bank_free(bank) }
        print("rate,frames,voices,case,trials,onset_frame,p50_us,p95_us,p99_us,incl_send99_us,sustain_cpu_us,late,pcm_hash")
        for rate in [48_000, 96_000] {
            for voices in [64, 256, 1024] {
                let synth = neiro_synth_create(bank, Double(rate), UInt32(voices))
                require(synth != nil && neiro_synth_configure(synth, NEIRO_GM.rawValue, 0, nil, 0) != 0,
                        "Cannot create GM synth")
                guard let live = neiro_live_create_ex(synth, nil, NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue, nil) else {
                    neiro_synth_free(synth)
                    exit(1)
                }
                defer { neiro_live_free(live) }
                for test in Pattern.allCases {
                    measure(live, test, rate: rate, frames: frames, capacity: voices, trials: count, micros: micros)
                }
            }
        }
    }
}
