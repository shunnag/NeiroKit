// SPDX-License-Identifier: MIT
import CoreMIDI
import Darwin
import NeiroKit

extension Latency {
    static func selfTest(_ bank: SoundFont) throws {
        for (running, ready, received, expected) in [(false, 2, 1, Probe.Stall.engine),
                                                     (false, 1, 1, .engine), (true, 1, 1, .warmup),
                                                     (true, 2, 1, .input), (true, 2, 2, .render)] {
            let reason = Probe.Stall.reason(running: running, trial: 2, ready: ready, received: received)
            try require(reason == expected, "Incorrect timeout diagnosis")
        }
        try checkInputTiming(bank)
        try checkOfflineReport(bank)
        for input in [[], ["--midi", "3"], ["--offline", "--input-timing"], ["--offline", "--rate", "0"],
                      ["--offline", "--frames", "1025"], ["--offline", "--frames", "96"],
                      ["--offline", "--frames", "0"], ["--offline", "--rate", "48000", "--rate", "48000"],
                      ["--built-in", "--rate", "48000"], ["--built-in", "--frames", "64"], ["--built-in", "--trials", "3"],
                      ["--built-in", "--input-timing", "--input-timing"],
                      ["--built-in", "--raw", "--raw"], ["--built-in", "--held", "3"],
                      ["--built-in", "--backing", "missing"], ["--built-in", "--backing"],
                      ["--built-in", "--held", "8", "--backing", "pan"],
                      ["--built-in", "--backing", "volume", "--held", "0"],
                      ["--built-in", "--midi", "2", "--midi", "1"]] {
            try require((try? Options(input)) == nil, "Invalid arguments accepted")
        }
        for count in [2, 5, 73, 125, 292, 2000] {
            let phases = (0...1).flatMap { parity in
                (0..<count).map { DeviceRun.phase($0, count, parity) }
            }
            try require(phases.sorted() == Array(0..<(2 * count)), "Repeated target phase")
        }
        for mode in ["pan", "volume"] {
            let args = try Options(["--built-in", "--backing", mode, "--held", "256"])
            try require(args.backing?.rawValue == mode, "Backing controls lost")
        }
        let cases: [(Int, Int, Int, Int, Score.Backing)] = [
            (44100, 32, 0, 1, .varied), (48000, 64, 8, 8, .varied),
            (48000, 128, 64, 8, .varied), (96000, 512, 64, 8, .varied),
            (96000, 1024, 8, 8, .varied), (48000, 64, 64, 8, .pan),
            (96000, 128, 256, 8, .pan), (96000, 128, 256, 8, .volume)
        ]
        for (rate, frames, held, keys, controls) in cases {
            let standard = Score(bank: bank, rate: rate, frames: frames, keys: keys,
                                 midi2: false, held: held, refresh: false, controls: controls)
            let missing = try standard.indistinguishableKey(starting: standard.start)
            try require(missing == nil, "Test chord lost a key")
            // Force just the highest incoming key out of range on part 1.
            let highest = standard.keys.max()!
            let absent = try standard.indistinguishableKey { live in
                try standard.start(live)
                try require(live.sendSystemExclusive([0xf0, 0x43, 0x10, 0x4c, 8, 0, 0x10, highest - 1, 0xf7]),
                            "Key limit refused")
            }
            try require(absent == highest, "A missing key passed the chord check")
            let backing = try standard.backing()
            let reference = try standard.reference(warm, backing: backing)
            for midi2 in [false, true] {
                for refresh in [false, true] {
                    let s = Score(bank: bank, rate: rate, frames: frames, keys: keys,
                                  midi2: midi2, held: held, refresh: refresh, controls: controls)
                    try offline(s, warm, reference, backing: backing)
                }
            }
        }
        print("Verified phase coverage, MIDI 1.0 and 2.0, splits and PCM at 32, 64, 128, 512 and 1024 frames")
    }

    private static func checkOfflineReport(_ bank: SoundFont) throws {
        let defaults = try Options(["--offline"])
        try require(defaults.offline && defaults.rate == 48000 && defaults.frames == 64, "Wrong offline defaults")
        for (rate, frames, midi) in [(44100, 32, 1), (48000, 64, 2), (96000, 256, 2)] {
            let args = ["--offline", "--rate", String(rate), "--frames", String(frames), "--midi", String(midi),
                        "--backing", "volume", "--held", "256", "--trials", "4"]
            for raw in [false, true] {
                let opts = try Options(args + (raw ? ["--raw"] : []))
                let rows = try offlineReport(bank, opts).split(separator: "\n").map { $0.split(separator: ",") }
                let n = raw ? 4 : 1
                try require(rows.count == 2 * n + 1 && rows.allSatisfy { $0.count == (raw ? 15 : 17) }, "Offline CSV")
                for i in 0..<n {
                    let first = rows[1 + i], second = rows[1 + i + n]
                    try require(first[5] == "0" && second[5] == "1" && first[6] == "volume" &&
                                first.last == second.last && UInt64(first.last!, radix: 16) != nil, "Offline modes disagree")
                    if raw {
                        let slot = i % ((frames + 63) / 64)
                        let hit = Int(first[9]) ?? -1
                        try require(Int(first[7]) == i && Int(first[8]) == slot && first[9] == second[9] &&
                                    (slot * 64..<min(frames, (slot + 1) * 64)).contains(hit), "Offline offset")
                    } else {
                        try require(first[7] == "4" && Int(first[13]) == 4 * (warm + 2), "Offline counts")
                    }
                }
            }
        }
    }

    private static func checkInputTiming(_ bank: SoundFont) throws {
        // The slowest delivery has the shortest wait after reception.
        let score = Score(bank: bank, rate: 48000, frames: 64, keys: 1,
                          midi2: true, held: 64, refresh: false, controls: .pan)
        let packets: [(Double, Double, Double)] = [(900, 1000, 950), (20, 600, 220),
                                                    (60, 700, 360), (50, 800, 250)]
        let trials = packets.enumerated().map { i, t in
            Trial(phase: i, slot: 0, first: 0, sendError: 0, midi: t.0, submit: 1, render: 12,
                  cpu: 10, heldCPU: 6, onset: t.1, ready: t.2)
        }
        let pass = Pass(trials: trials)
        for raw in [false, true] {
            var flags = ["--built-in", "--trials", "4", "--backing", "pan", "--keys", "1"]
            if raw { flags.append("--raw") }
            func rows(_ args: [String]) throws -> [[Substring]] {
                let csv = try report([[pass]], [score], Options(args)) { _ in }
                return csv.split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false) }
            }
            let original = try rows(flags)
            let expanded = try rows(flags + ["--input-timing"])
            let extra = raw ? 2 : 8
            try require(original.count == (raw ? 5 : 2) && original.count == expanded.count, "Missing trials")
            for (a, b) in zip(original, expanded) {
                try require(a.count == (raw ? 19 : 25) && b.dropLast(extra).elementsEqual(a), "CSV changed")
            }
            let expected: [[Double]] = raw ? [[100, 50], [580, 200], [640, 300], [750, 200]]
                                          : [[580, 750, 750, 650, 300, 750, 1000, 900]]
            for (row, want) in zip(expanded.dropFirst(), expected) {
                try require(row.suffix(extra).compactMap { Double($0) } == want, "Incorrect input timing")
            }
        }
    }

    // Force a full chord at each eligible boundary, plus invalid partial
    // deliveries inside one block and across two successive blocks.
    private static func offline(_ s: Score, _ hitBlock: Int, _ ref: Score.Reference, backing: [Float]) throws {
        let probe = try Probe(s, backing: backing)
        var run = 0
        for slot in 0..<s.slots {
            let firstSplit = slot == 0 || slot == s.slots - 1 ? 1 : s.keys.count
            for prefix in firstSplit...s.keys.count {
                run += 1
                try s.start(probe.live)
                probe.command.store(run, ordering: .releasing)
                for _ in 0..<hitBlock { probe.pull(mach_absolute_time(), 1) }
                try require(probe.ready.load(ordering: .acquiring) == run, "No warmup")
                let stamp = 1 + UInt64((Double(slot * 64) * s.ticks).rounded())
                if prefix == s.keys.count {
                    s.packet(stamp, 0..<prefix) { probe.receive($0) }
                } else {
                    let a = s.packet(stamp, 0..<prefix) { probe.live.receiveTranslatingMIDI2($0, group: 0) }
                    let next = 1 + UInt64((Double(min(s.frames, (slot + 1) * 64)) * s.ticks).rounded())
                    let b = s.packet(next, prefix..<s.keys.count) { probe.live.receiveTranslatingMIDI2($0, group: 0) }
                    try require(a == prefix && b == s.keys.count - prefix, "Partial packet refused")
                }
                probe.pull(mach_absolute_time(), 1)
                try require(probe.done.load(ordering: .acquiring) < run, "Missing second block")
                probe.pull(mach_absolute_time(), 1 + UInt64((Double(s.frames) * s.ticks).rounded()))
                let bits = probe.samples()
                let match = ref.bits[bits]
                try require(probe.done.load(ordering: .acquiring) == run && probe.hit.block == hitBlock &&
                            probe.failure.load(ordering: .acquiring) == 0, "Missing chord")
                try require(prefix == s.keys.count ? match == slot : match == nil, "Split validation failed")
                var bad = bits
                bad[37] ^= 1
                try require(ref.bits[bad] == nil, "Corrupt sample accepted")
            }
        }
        try require(probe.live.overruns == 0 && probe.count.load(ordering: .acquiring) == s.slots, "Offline queue failed")
    }
}
