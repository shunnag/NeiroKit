// SPDX-License-Identifier: MIT
// Time the block that STARTS the backing notes, separately from the
// following block. The host clock, thread clock and waveform are distinct.
import Darwin
import Foundation
import NeiroCore

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

private enum Scene: String {
    case gm, gm2, xg, gs, varied
    var profile: NeiroProfile {
        switch self {
        case .gm: NEIRO_GM
        case .gm2, .varied: NEIRO_GM2
        case .xg: NEIRO_XG
        case .gs: NEIRO_SC88_PRO
        }
    }
}

private struct Times {
    var cpu: [Double], wall: [Double]
    var both = 0
    let deadline: Double
    init(_ trials: Int, _ deadline: Double) {
        self.deadline = deadline
        cpu = []
        cpu.reserveCapacity(trials)
        wall = []
        wall.reserveCapacity(trials)
    }
    mutating func record(_ ns: UInt64, _ elapsed: Double) {
        let us = Double(ns) / 1000
        if us > deadline && elapsed > deadline { both += 1 }
        cpu.append(us)
        wall.append(elapsed)
    }
    func report() -> String {
        func metrics(_ data: [Double]) -> String {
            let xs = data.sorted()
            let p50 = xs[(xs.count - 1) / 2], p99 = xs[(99 * xs.count - 1) / 100]
            return String(format: "%.4f,%.4f,%.4f,%.4f,%d", xs.reduce(0, +) / Double(xs.count),
                          p50, p99, xs.last!, xs.count { $0 > deadline })
        }
        return metrics(cpu) + "," + metrics(wall) + ",\(both)"
    }
}

private func test(_ bank: OpaquePointer, _ scene: Scene, _ count: Int, _ rate: Int, _ frames: Int,
                  _ trials: Int, _ batch: Bool, _ micros: Double) {
    guard let synth = neiro_synth_create(bank, Double(rate), 1024) else { fail("Cannot build synth") }
    guard neiro_synth_configure(synth, scene.profile.rawValue, 0, nil, 0) == 1,
          let live = neiro_live_create_ex(synth, nil, NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue, nil) else {
        neiro_synth_free(synth)
        fail("Cannot create live instrument")
    }
    defer { neiro_live_free(live) }
    let width = 2 * frames
    let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 2 * width)
    defer { buffer.deallocate() }
    let parts = (count + 31) / 32
    let otherParts = max(1, parts - 1)
    var notes: [UInt8] = []
    for part in 1...parts {
        let status = UInt8(0xb0 | part)
        let varied = scene == .varied
        for (cc, amount) in [(91, 0), (93, 0), (10, 8 + 12 * part), (7, 16 + 3 * part),
                             (74, varied ? 28 + 8 * part : 64), (1, varied && part == 1 ? 96 : 0)] {
            if neiro_live_send(live, 0, status, UInt8(cc), UInt8(amount), 0) != 1 { fail("CC rejected") }
        }
    }
    // Keep a single part together and interleave the other parts by key,
    // as in the live input test. No two notes occupy the same part/key.
    for i in 0..<count {
        let part = i < 32 ? 1 : 2 + (i - 32) % otherParts
        let key = count < 32 ? 69 - count / 2 + i : (i < 32 ? 44 + i : 44 + (i - 32) / otherParts)
        notes += [UInt8(0x90 | part), UInt8(key), 102]
    }
    let budget = Double(frames) * 1e6 / Double(rate)
    var first = Times(trials, budget), next = Times(trials, budget)
    var hash: UInt64 = 14695981039346656037
    var onset = -1
    for i in -16..<trials {
        for part in 1...parts {
            if neiro_live_send(live, 0, UInt8(0xb0 | part), 120, 0, 0) != 1 { fail("Clear rejected") }
        }
        neiro_live_render_planar(live, buffer, buffer + frames, frames, 0)
        if batch {
            if neiro_live_send_channels(live, 0, notes, notes.count, 0) != 1 { fail("Batch rejected") }
        } else {
            for p in stride(from: 0, to: notes.count, by: 3) {
                if neiro_live_send(live, 0, notes[p], notes[p + 1], notes[p + 2], 0) != 1 { fail("Note rejected") }
            }
        }
        // Time consumption on the audio thread. Allocation, submission
        // and the analysis of the previous block run outside this interval.
        let c0 = threadNS()
        let t0 = mach_absolute_time()
        neiro_live_render_planar(live, buffer, buffer + frames, frames, 0)
        let t1 = mach_absolute_time()
        let c1 = threadNS()
        let t2 = mach_absolute_time()
        neiro_live_render_planar(live, buffer + width, buffer + width + frames, frames, 0)
        let t3 = mach_absolute_time()
        let c2 = threadNS()
        if i < 0 { continue }
        first.record(c1 - c0, Double(t1 - t0) * micros)
        next.record(c2 - c1, Double(t3 - t2) * micros)
        for j in 0..<(2 * width) {
            let value = buffer[j]
            if !value.isFinite { fail("Invalid output") }
            if i == 0 && abs(value) >= 1e-7 {
                let position = j / width * frames + j % frames
                if onset < 0 || onset > position { onset = position }
            }
            hash = (hash ^ UInt64(value.bitPattern)) &* 1099511628211
        }
    }
    if neiro_live_overruns(live) != 0 { fail("Dropped input") }
    if onset == -1 { fail("No piano sound in two blocks. Check preset 0:0 and block duration.") }
    let input = batch ? "batch" : "single"
    let identity = "\(scene.rawValue),\(rate),\(frames),\(count),\(trials),\(input),\(onset)," + String(format: "%016llx", hash)
    print(identity + ",start," + first.report())
    print(identity + ",next," + next.report())
}

@main private enum Burst {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 8, let rate = Int(args[2]), (8000...192000).contains(rate),
              let frames = Int(args[3]), (1...4096).contains(frames),
              let trials = Int(args[4]), (1...50000).contains(trials), ["single", "batch"].contains(args[5])
        else { fail("Expected SF2 rate frames trials single|batch keys profiles") }
        let counts = args[6].components(separatedBy: ",").map { item -> Int in
            guard let n = Int(item), (1...256).contains(n) else { fail("Expected 1 to 256 keys") }
            return n
        }
        let scenes = args[7].components(separatedBy: ",").map { item -> Scene in
            guard let s = Scene(rawValue: item) else { fail("Expected gm,gm2,gs,xg,varied") }
            return s
        }
        var time = mach_timebase_info_data_t()
        guard mach_timebase_info(&time) == KERN_SUCCESS && time.denom != 0 else { fail("Clock unavailable") }
        let micros = Double(time.numer) / Double(time.denom) / 1000
        var piano = NeiroPresetAddress()
        guard let raw = neiro_bank_open_ex(args[1], NEIRO_BANK_MAPPED.rawValue, nil) else { fail("Cannot load SF2") }
        let prepared = neiro_bank_prepare(raw, &piano, 1, 256 << 20, nil)
        neiro_bank_free(raw)
        guard let prepared else { fail("Cannot prepare 0:0 within 256 MiB") }
        defer { neiro_bank_free(prepared) }
        print("profile,rate,frames,keys,trials,input,onset,pcm,block,cpu_mean_us,cpu50_us,cpu99_us,cpu_max_us,cpu_late," +
              "wall_mean_us,wall50_us,wall99_us,wall_max_us,wall_late,both_late")
        for scene in scenes {
            for count in counts { test(prepared, scene, count, rate, frames, trials, args[5] == "batch", micros) }
        }
    }
}
