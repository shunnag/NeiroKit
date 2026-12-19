// SPDX-License-Identifier: MIT
// Local diagnostic. FluidSynth or another reference renderer runs out of process.
// All temporary MIDI and raw PCM files stay in the caller's scratch directory.
import Darwin
import Foundation
import NeiroCore

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let framesPerMS = 48
private let slotMS = 1600
private let attackMS = 100
private let heldMS = 800
private let window = framesPerMS * heldMS
private let slot = framesPerMS * slotMS

private enum Sweep: String {
    case standard = "--notes", velocity = "--velocity", pan = "--pan", selected = "--pan-at"
    var panning: Bool { self == .pan || self == .selected }
}

private struct Note {
    var program: UInt8
    var key: UInt8
    var velocity: UInt8
    var bank: UInt8 = 0
    var drums: Bool { bank == 128 }
    var pan: UInt8 = 64
    var channel: UInt8 { drums ? 9 : 0 }

    // Numeric addresses avoid ambiguous preset names. Channel 10
    // selects kits, and the GS MSB identifies melodic banks 0...127.
    static func targets(_ string: String) throws -> [Note] {
        let addresses = string.split(separator: ",", omittingEmptySubsequences: false)
        guard (1...128).contains(addresses.count) else { throw Failure("Use 1 to 128 addresses") }
        return try addresses.map { address in
            let fields = address.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 4, let b = UInt8(fields[0]), b <= 128,
                  let p = UInt8(fields[1]), p <= 127, let k = UInt8(fields[2]), k <= 127,
                  let v = UInt8(fields[3]), (1...127).contains(v) else {
                throw Failure("Use bank:program:key:velocity with zero-based SF2 addresses")
            }
            return Note(program: p, key: k, velocity: v, bank: b)
        }
    }

    // The selected-preset sweep replaces Program Change on the local
    // side with exact SF2 selection, bypassing MIDI fallback policies.
    func events(_ send: (Int, [UInt8]) -> Void) {
        let ch = channel
        for (cc, value): (UInt8, UInt8) in [(120, 0), (121, 0), (0, drums ? 0 : bank), (32, 0), (7, 127),
                                          (10, pan), (11, 127), (91, 0), (93, 0), (64, 0), (66, 0)] {
            send(0, [0xb0 | ch, cc, value])
        }
        send(8, [0xc0 | ch, program])
        send(16, [0xe0 | ch, 0, 64])
        send(attackMS, [0x90 | ch, key, velocity])
        send(attackMS + heldMS, [0x80 | ch, key, 0])
        send(1552, [0xb0 | ch, 120, 0])
    }
}

// Setting the MIDI sends to zero still leaves SF2 generator 15/16 sends.
// Mute the return levels in NeiroKit as well as passing -R no -C no.
private func muteReturns(_ send: ([UInt8]) -> Void) {
    for address: UInt8 in [0x33, 0x3a, 0x58] {
        let checksum = (0 &- 0x41 &- address) & 127
        send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 1, address, 0, checksum, 0xf7])
    }
}

private func sequence(_ notes: [Note]) -> Data {
    // Type 0 at 120 BPM, 1,000 ticks/quarter. All deltas fit two bytes.
    var track = Data([0, 0xff, 0x51, 3, 0x07, 0xa1, 0x20])
    var last = 0
    func delta(_ ms: Int) {
        let ticks = 2 * (ms - last)
        if ticks > 127 { track.append(0x80 | UInt8(ticks >> 7)) }
        track.append(UInt8(ticks & 127))
        last = ms
    }
    muteReturns { bytes in
        track.append(contentsOf: [0, 0xf0, UInt8(bytes.count - 1)])
        track.append(contentsOf: bytes.dropFirst())
    }
    for (i, note) in notes.enumerated() {
        note.events { ms, bytes in
            delta(i * slotMS + ms)
            track.append(contentsOf: bytes)
        }
    }
    delta(notes.count * slotMS)
    track.append(contentsOf: [0xff, 0x2f, 0])
    var data = Data("MThd".utf8)
    data.append(contentsOf: [0, 0, 0, 6, 0, 0, 0, 1, 0x03, 0xe8])
    data.append(contentsOf: "MTrk".utf8)
    withUnsafeBytes(of: UInt32(track.count).bigEndian) { data.append(contentsOf: $0) }
    data.append(track)
    return data
}

private struct Level {
    let rmsDB: Double
    let peak: Double
    let onset: Int
    let envelope: [Double]
    let rightShare: Double
    var silent: Bool { peak <= 0.000000316227766 } // -130 dBFS

    init(_ samples: UnsafeBufferPointer<Float>) throws {
        let width = 2 * framesPerMS * 10
        var sums = [Double](repeating: 0, count: heldMS / 10)
        var top = 0.0, right = 0.0
        for (i, sample) in samples.enumerated() {
            guard sample.isFinite else { throw Failure("Non-finite PCM") }
            let x = Double(sample)
            top = max(top, abs(x))
            sums[i / width] += x * x
            if i & 1 != 0 { right += x * x }
        }
        let total = sums.reduce(0, +)
        rightShare = total > 0 ? min(1, right / total) : 0
        rmsDB = 10 * log10(max(1e-18, total / Double(samples.count)))
        peak = top
        envelope = sums.map(sqrt)
        let threshold = max(0.00005, 0.01 * top)
        onset = samples.firstIndex(where: { abs(Double($0)) > threshold }).map { $0 / 2 } ?? -1
    }

    func similarity(_ other: Self) -> Double {
        var xy = 0.0, xx = 0.0, yy = 0.0
        for (x, y) in zip(envelope, other.envelope) {
            xy += x * y
            xx += x * x
            yy += y * y
        }
        return xy / max(1e-18, sqrt(xx * yy))
    }
}

private func log(_ value: String) {
    FileHandle.standardError.write(Data((value + "\n").utf8))
}

private struct Comparison {
    let executable: URL
    let directory: URL
    let sweep: Sweep
    let peer: Bool
    private var balances = [Double]()
    private var correction = 0.0
    private var differences = [Double]()
    private var silentPairs = 0, oneSided = 0, otherPresets = 0

    init(_ executable: URL, _ directory: URL, _ sweep: Sweep, peer: Bool) {
        self.sweep = sweep
        self.executable = executable
        self.directory = directory
        self.peer = peer
    }

    // One external process per batch. The timeline exposes the same sample
    // offsets as the live GM input and needs no SMF parser on the peer side.
    private func renderPeer(_ bank: URL, _ notes: [Note], _ output: URL) throws {
        var events = ""
        for (index, note) in notes.enumerated() {
            note.events { ms, bytes in
                let frame = index * slot + ms * framesPerMS
                let b = bytes.count == 3 ? bytes[2] : 0
                events += "\(frame) \(bytes[0]) \(bytes[1]) \(b)\n"
            }
        }
        let end = slot * notes.count
        events += "\(end) 0 0 0\n"
        let timeline = directory.appendingPathComponent("timeline.txt")
        try Data(events.utf8).write(to: timeline, options: .atomic)
        let task = Process()
        task.executableURL = executable
        task.arguments = [bank.path, timeline.path, output.path]
        task.standardOutput = FileHandle.standardError
        try task.run()
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw Failure("External renderer stopped with status \(task.terminationStatus)")
        }
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == end * 2 * MemoryLayout<Float>.size else {
            throw Failure("Expected \(end) stereo Float32 frames from the external renderer")
        }
    }

    func render(_ bank: URL, _ notes: [Note], _ file: URL) throws {
        let input = directory.appendingPathComponent("events.mid")
        try sequence(notes).write(to: input, options: .atomic)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-n", "-i", "-q", "-f", "/dev/null", "-r", "48000", "-g", "0.2",
                             "-C", "no", "-R", "no", "-o", "synth.lock-memory=0",
                             "-o", "synth.polyphony=256", "-o", sweep == .selected ? "synth.midi-bank-select=gs" : "synth.midi-bank-select=gm",
                             "-T", "raw", "-O", "float", "-E", "little", "-F", file.path, bank.path, input.path]
        process.standardOutput = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("External render failed") }
    }

    mutating func run(_ bankURL: URL, _ notes: [Note], calibrate: Bool = false) throws {
        guard let bank = neiro_bank_open_ex(bankURL.path, NEIRO_BANK_MAPPED.rawValue, nil) else {
            throw Failure("Cannot load SF2")
        }
        defer { neiro_bank_free(bank) }
        guard let synth = neiro_synth_create(bank, 48000, 256) else { throw Failure("Cannot create synth") }
        defer { neiro_synth_free(synth) }
        guard neiro_synth_configure(synth, NEIRO_GM.rawValue, 0, nil, 0) != 0 else {
            throw Failure("GM initialization failed")
        }
        muteReturns { neiro_synth_send(synth, $0, $0.count) }

        if sweep == .selected {
            for n in notes {
                guard neiro_bank_has_region(bank, UInt16(n.bank), UInt16(n.program), -1, -1) != 0 else {
                    throw Failure("Missing SF2 preset \(n.bank):\(n.program)")
                }
            }
        }
        let pcmURL = directory.appendingPathComponent("notes.raw")
        defer { try? FileManager.default.removeItem(at: pcmURL) }
        if peer {
            try renderPeer(bankURL, notes, pcmURL)
        } else {
            try render(bankURL, notes, pcmURL)
        }
        let reference = try FileHandle(forReadingFrom: pcmURL)
        defer { try? reference.close() }
        var local = [Float](repeating: 0, count: slot * 2)
        var remote = [Float](repeating: 0, count: window * 2)
        for note in notes {
            var offset = 0
            func advance(_ ms: Int) {
                let end = ms * framesPerMS
                if end > offset {
                    local.withUnsafeMutableBufferPointer {
                        neiro_synth_render(synth, $0.baseAddress! + offset * 2, end - offset)
                    }
                }
                offset = end
            }
            var accepted = true
            note.events { ms, bytes in
                advance(ms)
                if sweep == .selected && bytes[0] & 0xf0 == 0xc0 {
                    accepted = neiro_synth_select(synth, UInt32(note.channel), UInt32(note.bank), UInt32(note.program)) != 0
                } else {
                    neiro_synth_send(synth, bytes, bytes.count)
                }
            }
            guard accepted else { throw Failure("Cannot select requested preset") }
            advance(slotMS)
            let count = slot * 2 * MemoryLayout<Float>.stride
            guard let input = try reference.read(upToCount: count), input.count == count else {
                throw Failure("Truncated stereo Float32 render")
            }
            let first = attackMS * framesPerMS * 2
            let samples = first..<(first + window * 2)
            let localLevel = try local.withUnsafeBufferPointer { try Level(.init(rebasing: $0[samples])) }
            let remoteLevel = try remote.withUnsafeMutableBufferPointer { buffer -> Level in
                let bytes = UnsafeMutableRawBufferPointer(buffer)
                let start = first * MemoryLayout<Float>.stride
                input.copyBytes(to: bytes, from: start..<(start + bytes.count))
                return try Level(.init(buffer))
            }
            var selection = NeiroSelection()
            let selected = neiro_synth_selection(synth, UInt32(note.channel), &selection) != 0
            let exact = selected && selection.has_preset != 0 && selection.bank == note.bank
                && selection.preset == note.program
            try report(note, localLevel, remoteLevel, exact, calibrate)
        }
    }

    mutating func report(_ note: Note, _ a: Level, _ b: Level, _ exact: Bool, _ calibrate: Bool) throws {
        let value = a.rmsDB - b.rmsDB
        if calibrate {
            guard exact, !a.silent, !b.silent, a.similarity(b) > 0.99 else {
                throw Failure("Sine calibration failed")
            }
            correction = value
            log(String(format: "Sine gain difference %.5f dB", correction))
            return
        }
        let result: String
        var delta = ""
        if !exact {
            result = "other-preset"
            otherPresets += 1
        } else if a.silent && b.silent {
            result = "both-silent"
            silentPairs += 1
        } else if a.silent || b.silent {
            result = a.silent ? "neiro-silent" : "reference-silent"
            oneSided += 1
        } else {
            result = "paired"
            differences.append(abs(value - correction))
            delta = String(format: "%.6f", value - correction)
        }
        let values = String(format: "%.6f,%.6f,%@,%d,%d,%.6f", a.rmsDB, b.rmsDB, delta,
                            a.onset, b.onset, a.similarity(b))
        var fields = "\(note.bank),\(note.program),\(note.key),\(note.velocity),\(result),\(values)"
        if sweep.panning {
            fields += ",\(note.pan),"
            if result == "paired" {
                let difference = a.rightShare - b.rightShare
                balances.append(abs(difference))
                fields += String(format: "%.6f,%.6f,%.6f", a.rightShare, b.rightShare, difference)
            } else {
                fields += ",,"
            }
        }
        print(fields)
    }

    func summary() throws {
        log("Paired \(differences.count), silent on both \(silentPairs), one silent \(oneSided), other presets \(otherPresets)")
        let sorted = differences.sorted()
        guard let max = sorted.last else { throw Failure("No matching audible presets") }
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        log(String(format: "Absolute RMS difference median %.4f dB, max %.4f dB, above 3 dB %d",
                   median, max, sorted.count { $0 > 3 }))
        if !balances.isEmpty {
            let levels = balances.sorted()
            let mid = (levels[(levels.count - 1) / 2] + levels[levels.count / 2]) / 2
            log(String(format: "Right-channel energy fraction, median absolute difference %.5f, max %.5f",
                       mid, levels[levels.count - 1]))
        }
    }
}

@main private enum GMReference {
    static func main() {
        do { try run() }
        catch {
            log("GM comparison failed. \(error)")
            exit(1)
        }
    }

    private static func run() throws {
        var args = CommandLine.arguments
        let peer = args.count > 1 && args[1] == "--peer"
        if peer { args.remove(at: 1) }
        guard (4...6).contains(args.count),
              let sweep = Sweep(rawValue: args.count >= 5 ? args[4] : "--notes"),
              (sweep == .selected) == (args.count == 6) else {
            throw Failure("Expected executable, SF2, temporary directory and optional sweep")
        }
        let targets = sweep == .selected ? try Note.targets(args[5]) : []
        let directory = URL(fileURLWithPath: args[3], isDirectory: true)
        let sine = directory.appendingPathComponent("sine.sf2")
        try TestSoundFont.data().write(to: sine, options: .withoutOverwriting)
        let test = Note(program: 0, key: 69, velocity: 127)
        var comparison = Comparison(URL(fileURLWithPath: args[1]), directory, sweep, peer: peer)
        try comparison.run(sine, [test], calibrate: true)
        let header = "bank,program,key,velocity,result,neiro_db,reference_db,delta_db,neiro_frame,reference_frame,envelope"
        print(header + (sweep.panning ? ",cc10,neiro_right,reference_right,delta_right" : ""))
        let generated = args[2] == "--sine"
        let bank = generated ? sine : URL(fileURLWithPath: args[2])
        let programs: ClosedRange<UInt8> = generated ? 0...1 : 0...127
        // Render in batches of one key and one velocity or pan. This
        // keeps temporary files below the size of a 128-note sweep.
        func batch(_ key: UInt8, _ velocity: UInt8, _ pan: UInt8 = 64) throws {
            try comparison.run(bank, programs.map {
                Note(program: $0, key: key, velocity: velocity, pan: pan)
            })
        }
        switch sweep {
        case .standard where generated:
            try comparison.run(sine, [test, Note(program: 1, key: 69, velocity: 100),
                                       Note(program: 0, key: 50, velocity: 90, bank: 128)])
        case .standard:
            for (key, velocity): (UInt8, UInt8) in [(60, 100), (69, 127), (48, 64), (84, 80)] {
                try batch(key, velocity)
            }
            try comparison.run(bank, (35...81).map { Note(program: 0, key: $0, velocity: 100, bank: 128) })
        case .velocity:
            for key: UInt8 in [48, 60, 84] {
                for value: UInt8 in [31, 62, 63, 64, 65, 96] { try batch(key, value) }
            }
        case .pan, .selected:
            for value: UInt8 in [0, 16, 32, 48, 64, 80, 96, 112, 127] {
                if sweep == .pan {
                    try batch(60, 100, value)
                } else {
                    var notes = targets
                    for i in notes.indices { notes[i].pan = value }
                    try comparison.run(bank, notes)
                }
            }
        }
        try comparison.summary()
    }
}
