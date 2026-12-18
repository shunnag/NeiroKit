// SPDX-License-Identifier: MIT
// Local diagnostic. FluidSynth runs as a separate command-line program.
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

private struct Note {
    var program: UInt8
    var key: UInt8
    var velocity: UInt8
    var drums = false
    var channel: UInt8 { drums ? 9 : 0 }

    // Use exactly the same messages and times for the two receivers.
    func events(_ send: (Int, [UInt8]) -> Void) {
        let ch = channel
        for (cc, value): (UInt8, UInt8) in [(120, 0), (121, 0), (0, 0), (32, 0), (7, 127),
                                          (10, 64), (11, 127), (91, 0), (93, 0), (64, 0), (66, 0)] {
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
    var silent: Bool { peak <= 0.000000316227766 } // -130 dBFS

    init(_ samples: UnsafeBufferPointer<Float>) throws {
        let width = 2 * framesPerMS * 10
        var sums = [Double](repeating: 0, count: heldMS / 10)
        var top = 0.0
        for (i, sample) in samples.enumerated() {
            guard sample.isFinite else { throw Failure("Non-finite PCM") }
            let x = Double(sample)
            top = max(top, abs(x))
            sums[i / width] += x * x
        }
        rmsDB = 10 * log10(max(1e-18, sums.reduce(0, +) / Double(samples.count)))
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
    private var correction = 0.0
    private var differences = [Double]()
    private var silentPairs = 0, oneSided = 0, otherPresets = 0

    init(_ executable: URL, _ directory: URL) {
        self.executable = executable
        self.directory = directory
    }

    func render(_ bank: URL, _ notes: [Note], _ file: URL) throws {
        let input = directory.appendingPathComponent("events.mid")
        try sequence(notes).write(to: input, options: .atomic)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-n", "-i", "-q", "-f", "/dev/null", "-r", "48000", "-g", "0.2",
                             "-C", "no", "-R", "no", "-o", "synth.lock-memory=0",
                             "-o", "synth.polyphony=256", "-o", "synth.midi-bank-select=gm",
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

        let pcmURL = directory.appendingPathComponent("notes.raw")
        try render(bankURL, notes, pcmURL)
        defer { try? FileManager.default.removeItem(at: pcmURL) }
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
            note.events { ms, bytes in
                advance(ms)
                neiro_synth_send(synth, bytes, bytes.count)
            }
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
            let exact = selected && selection.has_preset != 0 && selection.bank == (note.drums ? 128 : 0)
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
        print("\(note.drums ? 128 : 0),\(note.program),\(note.key),\(note.velocity),\(result),\(values)")
    }

    func summary() throws {
        log("Paired \(differences.count), silent on both \(silentPairs), one silent \(oneSided), other presets \(otherPresets)")
        let sorted = differences.sorted()
        guard let max = sorted.last else { throw Failure("No matching audible presets") }
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        log(String(format: "Absolute RMS difference median %.4f dB, max %.4f dB, above 3 dB %d",
                   median, max, sorted.count { $0 > 3 }))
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
        let args = CommandLine.arguments
        guard args.count == 4 else { throw Failure("Expected executable, SF2 and temporary directory") }
        let directory = URL(fileURLWithPath: args[3], isDirectory: true)
        let sine = directory.appendingPathComponent("sine.sf2")
        try TestSoundFont.data().write(to: sine, options: .withoutOverwriting)
        let test = Note(program: 0, key: 69, velocity: 127)
        var comparison = Comparison(URL(fileURLWithPath: args[1]), directory)
        try comparison.run(sine, [test], calibrate: true)
        print("bank,program,key,velocity,result,neiro_db,reference_db,delta_db,neiro_frame,reference_frame,envelope")
        if args[2] == "--sine" {
            try comparison.run(sine, [test, Note(program: 1, key: 69, velocity: 100),
                                       Note(program: 0, key: 50, velocity: 90, drums: true)])
        } else {
            let bank = URL(fileURLWithPath: args[2])
            for (key, velocity): (UInt8, UInt8) in [(60, 100), (69, 127), (48, 64), (84, 80)] {
                try comparison.run(bank, (0...127).map { Note(program: $0, key: key, velocity: velocity) })
            }
            try comparison.run(bank, (35...81).map { Note(program: 0, key: $0, velocity: 100, drums: true) })
        }
        try comparison.summary()
    }
}
