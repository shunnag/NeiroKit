// SPDX-License-Identifier: MIT
// Compile a separate copy against each XCFramework. No audio device is opened.
import Foundation
import NeiroKit

private struct Mismatch: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ ok: Bool, _ message: String) throws {
    if !ok { throw Mismatch(message) }
}

private func gs(_ body: [UInt8]) -> [UInt8] {
    let check = (0 &- body.reduce(0, &+)) & 127
    return [0xf0, 0x41, 0x10, 0x42, 0x12] + body + [check, 0xf7]
}

private struct Setup {
    let name: String
    let profile: MIDIProfile
    let extra: [UInt8]
    init(_ profile: MIDIProfile, _ name: String? = nil, _ extra: [UInt8] = []) {
        self.profile = profile
        self.name = name ?? profile.rawValue
        self.extra = extra
    }

    static let cases: [Setup] = [
        Setup(.gm), Setup(.sc55), Setup(.sc55Map), Setup(.sc88), Setup(.sc88Pro),
        Setup(.xg), Setup(.xgLite), Setup(.xgLiteExtended),
        Setup(.automatic, "auto-gm", [0xf0, 0x7e, 0x7f, 9, 1, 0xf7]),
        Setup(.automatic, "auto-gs", gs([0x40, 0, 0x7f, 0])),
        Setup(.automatic, "auto-xg", [0xf0, 0x43, 0x10, 0x4c, 0, 0, 0x7e, 0, 0xf7]),
        Setup(.sc88Pro, "gs-gate", gs([0x40, 0x41, 0x22, 1]) + gs([0x40, 3, 0, 1, 0x56])),
        Setup(.xg, "xg-control", [0xf0, 0x43, 0x10, 0x4c, 8, 0, 0x20, 74, 0xf7])
    ]

    func synthesizer(_ font: SoundFont, _ rate: Int) throws -> Synthesizer {
        try Synthesizer(soundFont: font, sampleRate: rate, polyphony: 32, configuration: .init(profile: profile))
    }

    func configure(_ synth: Synthesizer) {
        if !extra.isEmpty { synth.send(extra) }
        synth.send([0xc0, 1, 0xb0, 7, 95, 11, 107, 10, 34, 64, 127, 91, 33, 93, 27])
        synth.send([0xb0, 101, 0, 100, 0, 6, 4, 38, 0, 0xe0, 0, 67])
        synth.send([0xc2, 0, 0xb2, 7, 105, 11, 98, 10, 92, 91, 12, 64, 127], port: .b)
    }

    // Simulate a host that records held keys itself. Also stop partway
    // through running status on A and partway through SysEx on B.
    func save(_ font: SoundFont) throws -> Data {
        let source = try synthesizer(font, 44_100)
        configure(source)
        source.send([0x90, 69, 105])
        let played = source.render(frames: 4_096)
        try check(played.contains { abs($0) > 1e-6 }, "source did not sound")
        source.send([0x92, 69, 98, 0x82, 69, 0], port: .b)
        source.send([69, 0xf8])
        source.send([0xf0, 0x7f, 0x7f, 4, 1, 0], port: .b)
        let data = try source.snapshot()
        try check(source.activeVoices > 0, "saving stopped the held key")
        return data
    }

    func verify(_ state: Data, _ font: SoundFont, _ rate: Int) throws {
        let restored = try synthesizer(font, rate)
        let reference = try synthesizer(font, rate)
        configure(reference)
        // Count the original key-down in the host control too. Silence it
        // before rendering so the note serial matches without any tail.
        reference.send([0x90, 69, 105, 0xb0, 120, 0])
        reference.send([0x92, 69, 98, 0xb2, 120, 0], port: .b)
        try check(reference.activeVoices == 0, "failed to silence initial key")
        // A failed load must leave the previous settings and note intact.
        restored.send([0xc0, 0, 0x90, 69, 95])
        _ = restored.render(frames: 256)
        let prior = try restored.snapshot()
        let voices = restored.activeVoices
        try check(voices > 0, "missing voice before load")
        do {
            try restored.restore(Data(state.dropLast()))
            throw Mismatch("accepted a truncated snapshot")
        } catch is Synthesizer.SnapshotError {}
        try check(try restored.snapshot() == prior && restored.activeVoices == voices, "failed load changed state")

        try restored.restore(state)
        try check(restored.activeVoices == 0, "a voice survived restore")
        try check(try restored.snapshot() == state, "settings did not round-trip")
        for port in MIDIPort.allCases {
            for channel: UInt8 in 0..<16 {
                try check(restored.selection(channel: channel, port: port) == reference.selection(channel: channel, port: port),
                          "different tone on port \(port.rawValue), channel \(channel)")
            }
        }
        try check(restored.render(frames: 257).allSatisfy { $0 == 0 }, "old audio survived restore")
        _ = reference.render(frames: 257)

        #if CHECK_HOST_INPUT
        // Recreate the pedal-held key without interrupting the SysEx on B
        // or the first data byte already received on A. A UI can interleave
        // a complete controller message in exactly the same way.
        try check(restored.sendChannelMessage(0x92, 69, 98, port: .b), "host key down")
        try check(restored.sendChannelMessage(0x82, 69, port: .b), "host key up")
        try check(restored.sendChannelMessage(0xb0, 10, 53), "host pan")
        reference.send([0x92, 69, 98, 0x82, 69, 0], port: .b)
        reference.send([0xb0, 10, 53])
        try check(restored.activeVoices > 0, "missing pedal-held key")
        #endif

        // Complete both partial messages. The control is configured directly
        // by this version and receives the same input as whole messages.
        restored.send([77, 0xf7], port: .b)
        reference.send([0xf0, 0x7f, 0x7f, 4, 1, 0, 77, 0xf7], port: .b)
        restored.send(105)
        reference.send([0x90, 69, 105])
        func compare(_ frames: Int, _ phase: String) throws {
            let a = restored.render(frames: frames)
            let b = reference.render(frames: frames)
            try check(a.elementsEqual(b), "different PCM at \(phase)")
            try check(a.allSatisfy { $0.isFinite }, "non-finite PCM at \(phase)")
            if phase == "attack" { try check(a.contains { abs($0) > 1e-6 }, "silent key after restore") }
        }
        try compare(4_097, "attack")
        for s in [reference, restored] {
            s.send([0x80, 69, 0])
            s.send([0x92, 69, 98], port: .b)
        }
        try compare(2_047, "pedal and second port")
        for s in [reference, restored] {
            s.send([0xb0, 64, 0])
            s.send([0x82, 69, 0, 0xb2, 64, 0], port: .b)
        }
        try compare(4_111, "release")
        try check(try reference.snapshot() == restored.snapshot(), "different final state")
    }
}

@main
private enum SnapshotCompatibility {
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard (2...3).contains(args.count), ["write", "read"].contains(args[0]) else {
            throw Mismatch("Expected write|read DIRECTORY [SOUNDFONT]")
        }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let builtIn = folder.appendingPathComponent("test.sf2")
        if args.count == 2, args[0] == "write" {
            try TestSoundFont.data().write(to: builtIn, options: .withoutOverwriting)
        }
        let font = try SoundFont(url: args.count == 3 ? URL(fileURLWithPath: args[2]) : builtIn)
        print("setup,format,bytes,rate")
        for test in Setup.cases {
            let file = folder.appendingPathComponent(test.name + ".state")
            do {
                if args[0] == "write" {
                    let data = try test.save(font)
                    try data.write(to: file, options: .withoutOverwriting)
                    print("\(test.name),\(data[0]),\(data.count),44100")
                } else {
                    let state = try Data(contentsOf: file)
                    for rate in [44_100, 48_000, 96_000] {
                        try test.verify(state, font, rate)
                        print("\(test.name),\(state[0]),\(state.count),\(rate)")
                    }
                }
            } catch { throw Mismatch("\(test.name) \(error)") }
        }
    }

    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("Snapshot check failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
