// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import NeiroTestSupport

@main
struct Command {
    static let usage = """
    neiro make-test-bank <new.sf2> [--name <bank name>]
    neiro inspect <bank.sf2>
    neiro check-gm <bank.sf2>
    neiro probe   <bank.sf2>
    neiro verify-live <bank.sf2> <song.mid> [--rate HZ] [--measure FRAMES [--trace-cpu] [--trials N|stdin]]
    neiro play    <bank.sf2> <song.mid>
    neiro render  <bank.sf2> <song.mid> <new.wav>
    neiro resolve <bank.sf2> <msb> <lsb> <program> [--channel 1...16]

    Playback, probe, verify-live and resolve accept --map <config.json> and --profile <name>.
    Add --vl-gm to approximate missing factory VL voices with GM presets.
    Add --vl-breath to assign breath to VL pressure at full XG initialization.
    Add --extend-range to transpose the outer samples of pitched melodic presets.
    Add --import <other.sf2> BANK:PROGRAM[,BANK:PROGRAM...] to copy specific presets
    into memory for this invocation. Use SOURCE=DESTINATION (e.g. 0:0=8:107) to
    assign another slot. Later imports replace earlier presets at their destinations.
    Use --overlay <other.sf2> SOURCE=DESTINATION to keep the original layers outside
    the donor ranges, or --overlay-keys <other.sf2> SOURCE=DESTINATION 48=36,49=35
    to move selected keys at their original pitch. Options apply in argument order.
    Play, render and verify-live accept --polyphony <1...1024> (default 256 SF2 layers).
    Profiles: automatic, gm, gm2, sc55, sc55Map, sc88, sc88Pro, xg, mt32, xgLite, xgLiteExtended.
    MIDI bank and program numbers are decimal and zero-based.

    Make-test-bank writes an original sine fixture and never replaces an existing file.
    The bank name defaults to Neiro Sine. Use up to 255 printable ASCII characters.
    Other commands need a local SF2. Probe and verify-live use no speakers.
    Verify-live compares file and live output up to End of Track, with up
    to 512 MiB for decoded samples and one complete message per event.
    --rate selects 8000...384000 Hz (default 48000). --measure adds a fixed
    1...4096-frame timing run, including MIDI submission and rendering.
    Add --trace-cpu to sample the thread clock around each timed block.
    --trials repeats the timing passes with the same prepared samples.
    Use 1...1000 runs (default 1), or stdin for one trial per LF until EOF.
    """

    @MainActor static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] || args == ["-h"] { print(usage); return }
        do {
            func option(_ flag: String) throws -> String? {
                guard let i = args.firstIndex(of: flag) else { return nil }
                guard i + 1 < args.count else { throw NeiroError.output(usage) }
                let value = args[i + 1]
                args.removeSubrange(i...(i + 1))
                return value
            }
            if args.first == "make-test-bank" {
                let name = try option("--name")
                guard args.count == 2, !args[1].hasPrefix("--") else { throw NeiroError.output(usage) }
                let destination = URL(fileURLWithPath: args[1])
                if let name { try TestSoundFont.write(to: destination, name: name) }
                else { try TestSoundFont.write(to: destination) }
                print("Created a test SF2 with a 440 Hz sine at A4, an octave preset and a drum kit.")
                return
            }
            var imports: [(url: URL, presets: [SoundFontImport], overlay: Bool, keys: [SoundFontKeyMapping]?)] = []
            while let i = args.firstIndex(where: { ["--import", "--overlay", "--overlay-keys"].contains($0) }) {
                let keyed = args[i] == "--overlay-keys"
                let last = i + (keyed ? 3 : 2)
                guard last < args.count, !args[i + 1].hasPrefix("--") else { throw NeiroError.output(usage) }
                let addresses = try SoundFontImport.parseList(args[i + 2])
                let keys = keyed ? try SoundFontKeyMapping.parseList(args[last]) : nil
                imports.append((URL(fileURLWithPath: args[i + 1]), addresses, args[i] != "--import", keys))
                args.removeSubrange(i...last)
            }
            let map = try option("--map")
            let profile = try option("--profile")
            let channel = try option("--channel")
            let voices = try option("--polyphony")
            let frequency = try option("--rate")
            let measure = try option("--measure").map { value -> Int in
                guard let size = Int(value), (1...4096).contains(size) else { throw NeiroError.output(usage) }
                return size
            }
            let vlGM = args.contains("--vl-gm")
            if let i = args.firstIndex(of: "--vl-gm") { args.remove(at: i) }
            let vlBreath = args.contains("--vl-breath")
            if let i = args.firstIndex(of: "--vl-breath") { args.remove(at: i) }
            let extendRange = args.contains("--extend-range")
            if let i = args.firstIndex(of: "--extend-range") { args.remove(at: i) }
            let repeatOption = try option("--trials")
            guard let trials = TimingTrials(repeatOption ?? "1"), repeatOption == nil || measure != nil else {
                throw NeiroError.output(usage)
            }
            let traceCPU = args.contains("--trace-cpu")
            if let i = args.firstIndex(of: "--trace-cpu") { args.remove(at: i) }
            guard let command = args.first, !traceCPU || measure != nil, channel == nil || command == "resolve",
                  (frequency == nil && measure == nil) || command == "verify-live",
                  let rate = Int(frequency ?? "48000"), (8000...384_000).contains(rate),
                  voices == nil || ["play", "render", "verify-live"].contains(command),
                  let polyphony = Int(voices ?? "256"), (1...1024).contains(polyphony),
                  (command != "inspect" && command != "check-gm") || (profile == nil && map == nil && !vlGM && !vlBreath && !extendRange),
                  ["inspect": 2, "check-gm": 2, "probe": 2, "play": 3,
                   "verify-live": 3, "render": 4, "resolve": 5][command] == args.count else {
                throw NeiroError.output(usage)
            }
            var config = try map.map { try MIDIConfiguration(contentsOf: URL(fileURLWithPath: $0)) } ?? MIDIConfiguration()
            if vlGM { config.useGMForMissingVL = true }
            if vlBreath { config.useBreathForVLPressure = true }
            if extendRange { config.extendMelodicRange = true }
            if let profile {
                guard let mode = MIDIProfile(rawValue: profile) else { throw NeiroError.output(usage) }
                config.profile = mode
            }
            var bank = try SoundFont(url: URL(fileURLWithPath: args[1]))
            for item in imports {
                let donor = try SoundFont(url: item.url)
                if item.overlay {
                    bank = try bank.overlaying(presets: item.presets, from: donor, keys: item.keys)
                } else {
                    bank = try bank.importing(presets: item.presets, from: donor)
                }
            }
            if repeatOption == nil {
                print("\(bank.name) · \(bank.bitDepth)-bit · \(bank.presets.count) presets")
            }
            switch command {
            case "inspect":
                for p in bank.presets { print("\(p.bank)\t\(p.program)\t\(p.name)") }
            case "check-gm":
                let report = bank.generalMIDICoverage
                print("GM addresses · \(report.programCount)/128 programs · \(report.percussionKeyCount)/47 percussion keys")
                if !report.missingPrograms.isEmpty { print("Missing programs in bank 0 \(report.missingPrograms)") }
                if !report.missingPercussionKeys.isEmpty { print("Missing keys in 128:0 \(report.missingPercussionKeys)") }
            case "probe":
                try probe(bank, config)
            case "resolve":
                let address = args[2...4].compactMap { UInt8($0) }
                guard address.count == 3, address.allSatisfy({ $0 < 128 }),
                      let number = UInt8(channel ?? (config.profile == .mt32 ? "2" : "1")), (1...16).contains(number)
                else { throw NeiroError.output(usage) }
                let ch = number - 1
                let synth = try Synthesizer(soundFont: bank, configuration: config)
                synth.send([0xb0 | ch, 0, address[0], 32, address[1], 0xc0 | ch, address[2]])
                guard let pick = synth.selection(channel: ch) else { throw NeiroError.output(usage) }
                var target = "silence"
                if let t = pick.target {
                    let label = bank.presets.first { $0.bank == t.bank && $0.program == t.program }?.name ?? ""
                    target = "\(t.bank):\(t.program) \(label)"
                }
                let reason = pick.reason.map { " (\($0.rawValue))" } ?? ""
                print("\(pick.map.rawValue) · \(pick.kind.rawValue) · ch \(number) · \(pick.msb)/\(pick.lsb)/\(pick.program) → \(target) · \(pick.resolution.rawValue)\(reason)")
            default:
                let file = try MIDIFile(contentsOf: URL(fileURLWithPath: args[2]))
                if repeatOption == nil {
                    print(String(format: "%d MIDI events · %.3f seconds", file.events.count, file.duration))
                }
                if command == "verify-live" {
                    try LiveCheck(file: file, bank: bank, configuration: config, polyphony: polyphony,
                                  rate: rate).run(measuring: measure, traceCPU: traceCPU, trials: trials)
                } else if command == "play" {
                    let player = MIDIPlayer()
                    try await player.play(file, soundFont: bank, polyphony: polyphony, configuration: config)
                } else {
                    let renderer = try MIDIRenderer(file: file, soundFont: bank, polyphony: polyphony,
                                                    configuration: config)
                    try renderer.writeWave(to: URL(fileURLWithPath: args[3]))
                    print("Wrote \(renderer.totalFrames) stereo frames at 48000 Hz")
                }
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func probe(_ bank: SoundFont, _ config: MIDIConfiguration) throws {
        let synth = try Synthesizer(soundFont: bank, configuration: config)
        var peak: Float = 0, squares = 0.0, maxVoices = 0, count = 0
        for key: UInt8 in [60, 64, 67, 72] {
            synth.send([config.profile == .mt32 ? 0x91 : 0x90, key, 100])
            maxVoices = max(maxVoices, synth.activeVoices)
            for value in synth.render(frames: 12000) {
                guard value.isFinite else { throw NeiroError.output("Non-finite PCM.") }
                peak = max(abs(value), peak)
                squares += Double(value) * Double(value)
                count += 1
            }
        }
        synth.releaseNotes()
        guard peak > 0 else { throw NeiroError.output("No audio for the default melodic preset.") }
        print(String(format: "peak %.6f · RMS %.6f · %d voices", peak, sqrt(squares / Double(count)), maxVoices))
    }
}
