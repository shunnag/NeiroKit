// SPDX-License-Identifier: MIT
import CoreMIDI
import Foundation
import NeiroKit
import NeiroTestSupport

@main
struct Latency {
    static let usage = """
    Usage: latency --built-in [--bank PATH] [--keys 1|8] [--held 0|8|64|256] [--midi 1|2]
                             [--backing varied|pan|volume] [--trials N] [--raw] [--input-timing]
           latency --offline [--rate HZ] [--frames N] [--bank PATH] [--keys 1|8] [--held 0|8|64|256]
                             [--midi 1|2] [--backing varied|pan|volume] [--trials N] [--raw]
           latency --self-test
    --built-in runs a muted test on the Mac's built-in output at its current rate and buffer size.
    It requires 32 frames or a multiple of 64 through 1024. No device settings are changed.
    The source is a private Core MIDI port. Onset uses the audio timestamp, excluding any
    acoustic latency. Times are in microseconds. Use --raw for each attack instead of a summary.
    --input-timing adds times measured from entry into the Core MIDI receive callback.
    Defaults: generated sine, 8 new keys, 64 held keys, MIDI 2.0, 250 packets per refresh mode.
    --backing pan layers parts with different panning. volume also changes the level per part.
    Both require 64 or 256 held keys. The default varied setup also changes filters and pitch.
    N must be even (4 to 4000). Supply a bank with a short attack on bank 0, program 0.
    --offline checks attack PCM and reports CPU cost without opening any MIDI or audio device.
    Use 44100, 48000 or 96000 Hz, with 32 frames or a multiple of 64 through 1024.
    Defaults to 48000 Hz and 64 frames. No device or transport latency is measured.
    --self-test checks packet timing offline. It opens no audio or MIDI devices.
    """

    struct Options {
        var bank: String?
        var backing: Score.Backing?
        var keys = 8, held = 64, midi = 2, trials = 250
        var raw = false, inputTiming = false
        var offline = false, rate = 48000, frames = 64

        init(_ args: [String]) throws {
            let error = NeiroError.output(Latency.usage)
            offline = args.first == "--offline"
            guard offline || args.first == "--built-in" else { throw error }
            var flags = Set<String>()
            var input = args.dropFirst().makeIterator()
            while let flag = input.next() {
                guard flags.insert(flag).inserted else { throw error }
                if flag == "--raw" { raw = true; continue }
                if !offline && flag == "--input-timing" { inputTiming = true; continue }
                guard let value = input.next(), !value.isEmpty else { throw error }
                if flag == "--bank" { bank = value; continue }
                if flag == "--backing" {
                    guard let mode = Score.Backing(rawValue: value) else { throw error }
                    backing = mode
                    continue
                }
                guard let number = Int(value) else { throw error }
                switch flag {
                case "--rate" where offline && [44100, 48000, 96000].contains(number): rate = number
                case "--frames" where offline && (number == 32 || ((64...1024).contains(number) && number.isMultiple(of: 64))):
                    frames = number
                case "--keys" where [1, 8].contains(number): keys = number
                case "--held" where [0, 8, 64, 256].contains(number): held = number
                case "--midi" where [1, 2].contains(number): midi = number
                case "--trials" where number.isMultiple(of: 2) && (4...4000).contains(number): trials = number
                default: throw error
                }
            }
            if let backing, backing != .varied && held < 64 { throw error }
        }
    }

    static func bank(_ path: String?) throws -> SoundFont {
        let url = path.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        if path == nil { try TestSoundFont.data().write(to: url, options: .withoutOverwriting) }
        defer { if path == nil { try? FileManager.default.removeItem(at: url) } }
        return try SoundFont(url: url).preparing([.init(bank: 0, program: 0)], maximumSampleBytes: 256 << 20)
    }

    static func run(_ args: [String]) throws {
        if args == ["--help"] || args.isEmpty { print(usage); return }
        if args == ["--self-test"] { try selfTest(bank(nil)); return }
        let options = try Options(args)
        if options.offline {
            print(try offlineReport(bank(options.bank), options))
            return
        }
        let output = try Output.current()
        let instrument = try bank(options.bank)
        let scores = [false, true].map { refresh in
            Score(bank: instrument, rate: output.rate, frames: output.frames, keys: options.keys,
                  midi2: options.midi == 2, held: options.held, refresh: refresh, controls: options.backing ?? .varied)
        }
        if let key = try scores[0].indistinguishableKey(starting: scores[0].start) {
            throw NeiroError.output("Cannot distinguish MIDI key \(key) at the first boundary. Choose a faster preset covering all test keys.")
        }
        let backing = try scores[0].backing()
        let second = try scores[1].backing()
        try require(backing == second, "Refresh changed the backing")
        var references = [Int: Score.Reference]()
        for i in warm...warm + 1 { references[i] = try scores[0].reference(i, backing: backing) }
        var client = MIDIClientRef()
        // One client for the life of this process. Core MIDI disposes it at exit.
        let status = MIDIClientCreateWithBlock("NeiroKit latency" as CFString, &client, nil)
        try require(status == noErr, "Cannot create Core MIDI client (OSStatus \(status))")

        var passes = [[Pass](), [Pass]()]
        for (index, policy) in [0, 1, 1, 0].enumerated() {
            passes[policy].append(try DeviceRun.play(
                scores[policy], output: output, client: client,
                count: options.trials / 2, parity: index / 2,
                backing: backing, references: &references))
        }
        let csv = try report(passes, scores, options) { note in
            FileHandle.standardError.write(Data(note.utf8))
        }
        print(csv)
    }

    static func main() {
        do { try run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("latency: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
