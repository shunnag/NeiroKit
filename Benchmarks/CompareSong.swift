// SPDX-License-Identifier: MIT
// Run with "swift Benchmarks/CompareSong.swift" on a Mac. Each CLI owns
// its prepared bank. Only one CLI renders at a time, with no audio device.
import Foundation
import Darwin

private let usage = """
Usage: swift Benchmarks/CompareSong.swift OLD_NEIRO NEW_NEIRO BANK.sf2 SONG.mid
         [--pairs N] [--measure FRAMES] [other verify-live options]
Defaults: 4 pairs, 64 frames. The first pair starts with OLD_NEIRO.
"""

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private typealias Fields = [String: String]

private final class Client {
    private let task = Process()
    private let input = Pipe(), output = Pipe()
    let name: String

    init(_ name: String, _ path: String, _ args: [String]) throws {
        self.name = name
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["verify-live"] + args + ["--trials", "stdin"]
        task.standardInput = input
        task.standardOutput = output
        try task.run()
    }

    // Each request is one LF and the CLI flushes one line before waiting.
    func read(pair: Int = 0) throws -> Fields {
        if pair > 0 { try input.fileHandleForWriting.write(contentsOf: Data([10])) }
        var bytes = Data()
        while bytes.last != 10 {
            let more = output.fileHandleForReading.availableData
            guard !more.isEmpty, bytes.count + more.count <= 8192 else {
                throw Failure("\(name) did not return a complete measurement.")
            }
            bytes.append(more)
        }
        let line = String(decoding: bytes.dropLast(), as: UTF8.self)
        var result: Fields = [:]
        for token in line.split(separator: " ") {
            let parts = token.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, result.updateValue(String(parts[1]), forKey: String(parts[0])) == nil else {
                throw Failure("Invalid output from \(name).")
            }
        }
        print("pair=\(pair) build=\(name) \(line)")
        return result
    }

    func finish() throws {
        try input.fileHandleForWriting.close()
        let extra = try output.fileHandleForReading.readToEnd()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0, extra?.isEmpty != false else {
            throw Failure("\(name) did not finish cleanly.")
        }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if task.isRunning { task.terminate() }
        task.waitUntilExit()
    }
}

private struct Timing {
    let cpu: Double, p99: Double
    let late: Int

    init(_ fields: Fields, frames: Int, quantum: Int, rate: Int) throws {
        let blocks = (frames - 1) / quantum + 1
        guard fields["quantum"] == String(quantum), fields["rate"] == String(rate),
              fields["blocks"] == String(blocks),
              let cpu = Double(fields["cpuUs"] ?? ""), cpu.isFinite, cpu > 0,
              let p99 = Double(fields["p99Us"] ?? ""), p99.isFinite, p99 >= 0,
              let late = Int(fields["late"] ?? ""), (0...blocks).contains(late) else {
            throw Failure("Incomplete timing results or a different workload.")
        }
        self.cpu = cpu
        self.p99 = p99
        self.late = late
    }
}

private func compare(_ args: [String]) throws {
    guard args.count >= 4, !args.dropFirst(4).contains("--trials") else { throw Failure(usage) }
    var options = Array(args.dropFirst(2))
    func number(_ flag: String, _ fallback: Int, _ range: ClosedRange<Int>) throws -> Int {
        guard let i = options.indices.dropFirst(2).first(where: { options[$0] == flag }) else { return fallback }
        guard i + 1 < options.count, let n = Int(options[i + 1]), range.contains(n) else { throw Failure(usage) }
        options.removeSubrange(i...i + 1)
        return n
    }
    let pairs = try number("--pairs", 4, 1...1000)
    let quantum = try number("--measure", 64, 1...4096)
    let rate = try number("--rate", 48_000, 8000...384_000)
    options += ["--measure", String(quantum), "--rate", String(rate)]
    let old = try Client("old", args[0], options)
    defer { old.stop() }
    let a = try old.read()
    let new = try Client("new", args[1], options)
    defer { new.stop() }
    let b = try new.read()
    for field in ["hash", "frames", "messages", "sysex", "polyphony", "diff", "overruns"] {
        guard let expected = a[field], expected == b[field] else {
            throw Failure("Cannot compare performances. Check \(field).")
        }
    }
    guard let frames = Int(a["frames"] ?? ""), frames > 0, a["diff"] == "0", a["overruns"] == "0" else {
        throw Failure("Expected a nonempty song with matching file and live PCM, and no dropped input.")
    }
    func measure(_ client: Client, _ pair: Int) throws -> Timing {
        try Timing(client.read(pair: pair), frames: frames, quantum: quantum, rate: rate)
    }
    var before = [Timing](), after = [Timing]()
    for i in 1...pairs {
        if i % 2 == 1 {
            before.append(try measure(old, i))
            after.append(try measure(new, i))
        } else {
            after.append(try measure(new, i))
            before.append(try measure(old, i))
        }
    }
    try old.finish()
    try new.finish()
    func median(_ values: [Double]) -> String {
        let s = values.sorted()
        let m = (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
        return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), m)
    }
    let change = zip(before, after).map { ($1.cpu / $0.cpu - 1) * 100 }
    print("pairs=\(pairs) oldCpuUs=\(median(before.map(\.cpu))) newCpuUs=\(median(after.map(\.cpu))) " +
          "cpuChangePercent=\(median(change)) oldP99Us=\(median(before.map(\.p99))) " +
          "newP99Us=\(median(after.map(\.p99))) oldLate=\(before.map(\.late).reduce(0, +)) " +
          "newLate=\(after.map(\.late).reduce(0, +))")
}

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.dropFirst().first == "--help" { print(usage); exit(0) }
do {
    try compare(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
