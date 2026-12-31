// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

@Test func readsBothSampleDepths() throws {
    let sixteen = try Fixture.synth()
    let twentyFour = try Fixture.synth(Fixture.sf2(depth: 24))
    #expect(sixteen.soundFont.name == "Neiro Test")
    #expect(sixteen.soundFont.bitDepth == 16)
    #expect(twentyFour.soundFont.bitDepth == 24)
    #expect(sixteen.soundFont.presets.map(\.bank) == [0, 0, 128])
    #expect(sixteen.soundFont.presets.map(\.name) == ["Test Sine", "Octave", "Test Drum"])
    for synth in [sixteen, twentyFour] { synth.send([0x90, 69, 127]) }
    let a = sixteen.render(frames: 4400), b = twentyFour.render(frames: 4400)
    #expect(a != b)
    #expect(peak(a) > 0.1)
    #expect(abs(peak(a) - peak(b)) < 0.0001)
    #expect(abs(frequency(b) - 440) < 1)
}

// Two actual samples followed by the terminal record. Use synthetic data
// so these compatibility checks do not depend on any external SoundFont.
private func untypedBank(depth: Int = 16) throws -> (data: Data, header: Int) {
    let zones = [
        Fixture.Zone(generators: [(43, 0x3f00)] + Fixture.base + [(53, 0)]),
        Fixture.Zone(generators: [(43, 0x7f40)] + Fixture.base + [(53, 1)]),
    ]
    var data = Fixture.sf2(depth: depth, zones: zones)
    if depth == 16 {
        let version = try #require(data.range(of: Data("ifil".utf8)))
        data[version.upperBound + 6] = 1
    }
    let header = try #require(data.range(of: Data("shdr".utf8))).upperBound + 4
    for i in 0...1 { data[header + 46 * i + 44] = 0 }
    return (data, header)
}

@Test func untypedSamplesMatchMonoWhenUnambiguous() throws {
    for depth in [16, 24] {
        let (data, header) = try untypedBank(depth: depth)
        var mono = data
        for i in 0...1 { mono[header + 46 * i + 44] = 1 }
        let source = try Fixture.bank(data)
        let address = SoundFontAddress(bank: 0, program: 0)
        let prepared = try source.preparing([address])
        let reference = try Fixture.synth(mono)
        #expect(source.presets == reference.soundFont.presets)
        #expect(source.bitDepth == depth)
        #expect(prepared.preparedSampleBytes == 2 * 100 * MemoryLayout<Float>.size)
        let live = try LiveInstrument(prepared: prepared, sampleRate: 44_000, polyphony: 16)
        let messages: [UInt8] = [0x90, 60, 64, 0x90, 69, 120]
        reference.setGain(0.5)
        reference.send(messages)
        let expected = reference.render(frames: 1024)
        #expect(peak(expected) > 0)
        #expect(live.sendChannelMessages(messages))
        var actual = [Float](repeating: 0, count: expected.count)
        actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(actual == expected)
    }
}

@Test func untypedSamplesStaySilentInMixedBanks() throws {
    let (data, header) = try untypedBank()
    let address = SoundFontAddress(bank: 0, program: 0)
    for i in 0...1 {
        var mixed = data
        mixed[header + i * 46 + 44] = 1
        let bank = try Fixture.bank(mixed)
        #expect(bank.hasRegion(at: address, key: 60) == (i == 0))
        #expect(bank.hasRegion(at: address, key: 69) == (i == 1))
    }
}

@Test func untypedSamplesNeedValidUnlinkedPCM() throws {
    let (data, header) = try untypedBank()
    // A nonzero link, empty or out-of-pool span, invalid sample rate,
    // unknown type, ROM or compressed flag disqualifies the entire guess.
    for (offset, value): (Int, UInt8) in [(42, 1), (43, 1), (24, 0), (20, 101), (25, 1),
                                          (39, 1), (44, 3), (45, 0x80), (44, 0x10)] {
        var invalid = data
        invalid[header + offset] = value
        #expect(throws: NeiroError.self) { try Fixture.bank(invalid) }
    }
}

@Test func rejectsInvalidInputs() throws {
    let data = Fixture.sf2()
    for n in [0, 1, 12, 56, data.count - 1] {
        #expect(throws: NeiroError.self) { try Fixture.bank(data.prefix(n)) }
    }
    for name in ["RIFF", "sfbk", "smpl", "phdr", "pbag", "inst", "igen", "shdr"] {
        var bad = data
        let range = try #require(bad.range(of: Data(name.utf8)))
        bad[range.lowerBound] = 0
        #expect(throws: NeiroError.self) { try Fixture.bank(bad) }
    }
    let badZone = Fixture.Zone(generators: [(53, 65535)])
    #expect(throws: NeiroError.self) { try Fixture.bank(Fixture.sf2(zones: [badZone])) }
    let bank = try Fixture.bank()
    #expect(throws: NeiroError.self) { try Synthesizer(soundFont: bank, sampleRate: 0) }
    #expect(throws: NeiroError.self) { try Synthesizer(soundFont: bank, polyphony: -1) }
    #expect(throws: NeiroError.self) { try Synthesizer(soundFont: bank, polyphony: 1025) }
}

@Test func globalsAndLocalRanges() throws {
    let zones = [
        Fixture.Zone(generators: Fixture.base + [(17, -500)]),
        Fixture.Zone(generators: [(43, 0x4500), (44, 0x3f00), (53, 0)]),
        Fixture.Zone(generators: [(43, 0x4545), (44, 0x7f40), (17, 500), (53, 1)]),
    ]
    let preset = Fixture.Patch(name: "Layer", bank: 2, program: 7, zones: [
        .init(generators: [(51, 12)]), .init(generators: [(43, 0x7f45), (41, 0)])
    ])
    let s = try Fixture.synth(Fixture.sf2(patches: [preset], zones: zones))
    #expect(s.select(bank: 2, program: 7))
    #expect(!s.select(bank: 10, program: 5))
    s.send([0x90, 68, 20, 70, 90])
    #expect(s.activeVoices == 0)
    s.send([0x90, 69, 40])
    let low = s.render(frames: 4400)
    #expect(peak(low) > 0.005 && peak(low, channel: 1) < 0.0001)
    #expect(abs(frequency(low) - 880) < 1)
    s.send([0xb0, 120, 0, 0x90, 69, 100])
    let high = s.render(frames: 4400)
    #expect(peak(high) < 0.0001 && peak(high, channel: 1) > 0.05)
}

@Test func samplePoolAboveSigned32BitBoundary() throws {
    // A sparse hole moves both the actual PCM and pdta across the 2 GiB boundary.
    var data = Fixture.sf2()
    func offset(_ id: String) throws -> Int { try #require(data.range(of: Data(id.utf8))).lowerBound }
    let sample = try offset("smpl")
    let sdta = try offset("sdta")
    let header = try offset("shdr") + 8
    for index in [4, sdta - 4, sample + 4] { data[index + 3] |= 0x80 }
    for index in [20, 24, 28, 32] { data[header + index + 3] |= 0x40 }
    try Fixture.withFile(data.prefix(sample + 8)) { url in
        let file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: UInt64(sample + 8) + (1 << 31))
        try file.write(contentsOf: data.dropFirst(sample + 8))
        try file.close()
        let synth = try Synthesizer(soundFont: SoundFont(url: url), sampleRate: 44000)
        synth.send([0x90, 69, 127])
        #expect(abs(frequency(synth.render(frames: 4400)) - 440) < 1)
    }
}

@Test func savedSelectionReopensLocalFileWithoutEmbeddingSamples() throws {
    let data = Fixture.sf2(depth: 24)
    let saved = try Fixture.withFile(data) { url in
        let ref = try SoundFontReference(url: url)
        let settings = try JSONEncoder().encode(ref)
        var restored = try JSONDecoder().decode(SoundFontReference.self, from: settings)
        let bank = try restored.open()
        #expect(restored.id == ref.id)
        #expect(restored.filename == url.lastPathComponent)
        #expect(bank.bitDepth == 24)
        #expect(bank.presets.count == 3)
        let fields = try #require(try JSONSerialization.jsonObject(with: settings) as? [String: Any])
        #expect(Set(fields.keys) == ["id", "filename", "bookmark", "securityScoped"])
        let encoded = try #require(fields["bookmark"] as? String)
        let bookmark = try #require(Data(base64Encoded: encoded))
        #expect(!bookmark.contains(data))
        return settings
    }
    var missing = try JSONDecoder().decode(SoundFontReference.self, from: saved)
    let original = missing
    #expect(throws: (any Error).self) { try missing.open() }
    #expect(missing == original)
    #expect(throws: NeiroError.self) { try SoundFontReference(url: URL(string: "https://example.org/a.sf2")!) }
}

#if os(macOS)
@Test func bookmarkRoundTripFollowsRenameAndKeepsSelectionID() throws {
    try Fixture.withFile(Fixture.sf2(depth: 24)) { url in
        let ref = try SoundFontReference(url: url)
        let saved = try JSONEncoder().encode(ref)
        let newURL = url.deletingLastPathComponent().appendingPathComponent("音色-\(UUID().uuidString).sf2")
        try FileManager.default.moveItem(at: url, to: newURL)
        defer { try? FileManager.default.removeItem(at: newURL) }
        var restored = try JSONDecoder().decode(SoundFontReference.self, from: saved)
        let bank = try restored.open()
        #expect(bank.bitDepth == 24)
        #expect(restored.id == ref.id)
        #expect(restored.filename == newURL.lastPathComponent)
        #expect(try restored.resolve().lastPathComponent == newURL.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: newURL.path))
    }
}
#endif
