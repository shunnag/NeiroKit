// SPDX-License-Identifier: MIT
import Foundation

extension Latency {
    // Nearest-rank percentiles. Keep all sends, including late wake-ups.
    static func report(_ passes: [[Pass]], _ scores: [Score], _ config: Options) throws {
        // Preserve the original CSV columns when no backing is requested.
        let head = "rate,frames,midi,held,keys,refresh," + (config.backing == nil ? "" : "backing,")
        var lines = [head + (config.raw
            ? "pass,phase,slot,onsetFrame,sendErrorUs,midiUs,submitUs,renderUs,cpuUs,heldCpuUs,onsetUs,readyUs"
            : "packets,midBlock,onset50Us,onset95Us,onset99Us,widthUs,midi99Us,submit99Us,ready99Us,"
              + "render99Us,cpuUs,heldCpuUs,missedPhase,missedOnset,active,late,cpuLate,gaps")]
        for i in scores.indices {
            let score = scores[i]
            let prefix = "\(score.rate),\(score.frames),\(config.midi),\(score.held),\(config.keys),\(i),"
                + (config.backing == nil ? "" : score.controls.rawValue + ",")
            let rows = passes[i].flatMap(\.trials)
            try require(rows.map(\.phase).sorted() == Array(0..<config.trials), "Incomplete phase coverage")
            let phases = score.duration / Double(rows.count)
            let outside = rows.count { $0.sendError >= phases }
            let late = rows.count { $0.ready > $0.onset }
            func total(_ field: KeyPath<Pass, Int>) -> Int {
                passes[i].reduce(0) { $0 + $1[keyPath: field] }
            }
            if config.raw {
                for (index, batch) in passes[i].enumerated() {
                    for r in batch.trials {
                        let times = [r.sendError, r.midi, r.submit, r.render, r.cpu, r.heldCPU, r.onset, r.ready]
                        lines.append(prefix + "\(index),\(r.phase),\(r.slot),\(r.first),"
                                     + times.map { String($0) }.joined(separator: ","))
                    }
                    let note = "refresh=\(i) pass=\(index) active=\(batch.active) gaps=\(batch.gaps) "
                        + "late=\(batch.late) cpuLate=\(batch.cpuLate)\n"
                    FileHandle.standardError.write(Data(note.utf8))
                }
            } else {
                func p(_ field: KeyPath<Trial, Double>, _ percent: Int) -> Double {
                    let rank = (rows.count * percent + 99) / 100
                    return rows.map { $0[keyPath: field] }.sorted()[rank - 1]
                }
                func average(_ field: KeyPath<Trial, Double>) -> Double {
                    rows.reduce(0.0) { $0 + $1[keyPath: field] } / Double(rows.count)
                }
                let middle = rows.count { $0.slot > 0 }
                let times = [p(\.onset, 50), p(\.onset, 95), p(\.onset, 99), p(\.onset, 99) - p(\.onset, 1),
                             p(\.midi, 99), p(\.submit, 99), p(\.ready, 99), p(\.render, 99),
                             average(\.cpu), average(\.heldCPU)]
                let totals = [outside, late, total(\.active), total(\.late), total(\.cpuLate), total(\.gaps)]
                lines.append(prefix + "\(rows.count),\(middle),"
                             + times.map { String($0) }.joined(separator: ",") + ","
                             + totals.map(String.init).joined(separator: ","))
            }
        }
        print(lines.joined(separator: "\n"))
    }
}
