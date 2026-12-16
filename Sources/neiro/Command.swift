// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit

@main
struct Command {
    static let usage = """
    neiro inspect <bank.sf2>
    neiro probe   <bank.sf2>
    neiro play    <bank.sf2> <song.mid>
    neiro render  <bank.sf2> <song.mid> <new.wav>

    A local SF2 file is required. Probe renders a short phrase without using the speakers.
    """

    @MainActor static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] || args == ["-h"] { print(usage); return }
        do {
            guard let command = args.first,
                  ["inspect": 2, "probe": 2, "play": 3, "render": 4][command] == args.count else {
                throw NeiroError.output(usage)
            }
            let bank = try SoundFont(url: URL(fileURLWithPath: args[1]))
            print("\(bank.name) · \(bank.bitDepth)-bit · \(bank.presets.count) presets")
            switch command {
            case "inspect":
                for p in bank.presets { print("\(p.bank)\t\(p.program)\t\(p.name)") }
            case "probe":
                try probe(bank)
            default:
                let file = try MIDIFile(contentsOf: URL(fileURLWithPath: args[2]))
                print(String(format: "%d MIDI events · %.3f seconds", file.events.count, file.duration))
                if command == "play" {
                    let player = MIDIPlayer()
                    try await player.play(file, soundFont: bank)
                } else {
                    let renderer = try MIDIRenderer(file: file, soundFont: bank)
                    try renderer.writeWave(to: URL(fileURLWithPath: args[3]))
                    print("Wrote \(renderer.totalFrames) stereo frames at 48000 Hz")
                }
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func probe(_ bank: SoundFont) throws {
        let synth = try Synthesizer(soundFont: bank)
        var peak: Float = 0, squares = 0.0, maxVoices = 0, count = 0
        for key: UInt8 in [60, 64, 67, 72] {
            synth.send([0x90, key, 100])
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
