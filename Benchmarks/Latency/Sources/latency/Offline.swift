// SPDX-License-Identifier: MIT
import Darwin
import NeiroKit

extension Latency {
    // Replay the same backing, UMP and render path as the built-in test,
    // without starting a MIDI client or an output device. There is no
    // presentation time here. Report work and sample offsets only.
    static func offlineReport(_ bank: SoundFont, _ options: Options) throws -> String {
        func score(_ refresh: Bool) -> Score {
            Score(bank: bank, rate: options.rate, frames: options.frames, keys: options.keys,
                  midi2: options.midi == 2, held: options.held, refresh: refresh, controls: options.backing ?? .varied)
        }
        let base = score(false)
        if let key = try base.indistinguishableKey(starting: base.start) {
            throw NeiroError.output("Cannot distinguish MIDI key \(key). Choose a faster preset covering all test keys.")
        }
        let backing = try base.backing()
        let reference = try base.reference(warm, backing: backing)
        let probes = try [base, score(true)].map { try Probe($0, backing: backing) }
        struct Reading {
            let slot: Int
            let submit, render, cpu, heldCPU: Double
            let pcm: UInt64
        }
        func run(_ probe: Probe, _ n: Int) throws -> Reading {
            let s = probe.score
            let slot = n % s.slots
            let stamp = 1 + UInt64((Double(slot * 64) * s.ticks).rounded())
            try s.start(probe.live)
            probe.command.store(n + 1, ordering: .releasing)
            for _ in 0..<warm { probe.pull(mach_absolute_time(), 1) }
            try require(probe.ready.load(ordering: .acquiring) == n + 1, "No offline warmup")
            s.packet(stamp, 0..<s.keys.count) { probe.receive($0) }
            probe.pull(mach_absolute_time(), 1)
            probe.pull(mach_absolute_time(), 1 + UInt64((Double(s.frames) * s.ticks).rounded()))
            try require(probe.done.load(ordering: .acquiring) == n + 1 && probe.hit.block == warm &&
                        probe.count.load(ordering: .acquiring) == n + 1 && probe.live.overruns == 0 &&
                        probe.failure.load(ordering: .acquiring) == 0, "Incomplete offline attack")
            let bits = probe.samples()
            try require(reference.bits[bits] == slot, "Offline attack differs from the scalar reference")
            let hash = bits.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
            let submit = probe.submitted.load(ordering: .relaxed) - probe.arrived.load(ordering: .relaxed)
            return Reading(slot: slot, submit: Double(submit) * s.micros,
                           render: Double(probe.hit.end - probe.hit.start) * s.micros,
                           cpu: Double(probe.hit.cpu) * 0.001,
                           heldCPU: Double(probe.heldCPU) * 0.001 / Double(warm - 1), pcm: hash)
        }
        var readings = [[Reading](), [Reading]()]
        for n in 0..<options.trials {
            // Alternate the first mode, keeping both at the same sample offset.
            for index in [n % 2, 1 - n % 2] { readings[index].append(try run(probes[index], n)) }
        }
        let columns = options.raw
            ? "trial,slot,onsetFrame,submitUs,renderUs,cpuUs,heldCpuUs,pcm"
            : "packets,submit99Us,render99Us,cpuUs,cpu99Us,heldCpuUs,active,late,cpuLate,pcm"
        var lines = ["rate,frames,midi,held,keys,refresh,backing," + columns]
        for (index, p) in probes.enumerated() {
            let rows = readings[index]
            let prefix = "\(base.rate),\(base.frames),\(options.midi),\(base.held),\(options.keys),\(index),\(base.controls.rawValue),"
            try require(p.active == rows.count * (warm + 2), "Incomplete offline render")
            if options.raw {
                for (trial, r) in rows.enumerated() {
                    let start = "\(trial),\(r.slot),\(reference.offsets[r.slot]),"
                    let values = [r.submit, r.render, r.cpu, r.heldCPU].map { String($0) }
                    lines.append(prefix + start + values.joined(separator: ",") + "," + String(r.pcm, radix: 16))
                }
            } else {
                func p99(_ key: KeyPath<Reading, Double>) -> Double {
                    rows.map { $0[keyPath: key] }.sorted()[(rows.count * 99 - 1) / 100]
                }
                func mean(_ key: KeyPath<Reading, Double>) -> Double {
                    rows.reduce(0) { $0 + $1[keyPath: key] } / Double(rows.count)
                }
                let values = [p99(\.submit), p99(\.render), mean(\.cpu), p99(\.cpu), mean(\.heldCPU)]
                let times = values.map { String($0) }.joined(separator: ",")
                let hash = rows.reduce(UInt64(14695981039346656037)) { ($0 ^ $1.pcm) &* 1099511628211 }
                lines.append(prefix + "\(rows.count),\(times),\(p.active),\(p.late),\(p.cpuLate)," + String(hash, radix: 16))
            }
        }
        return lines.joined(separator: "\n")
    }
}
