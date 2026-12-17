// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import NeiroTestSupport
import Testing

@Test func generatedSineBankMeasuresPitchAndReferenceLevel() throws {
    let bank = try Fixture.bank(TestSoundFont.data())
    #expect(bank.presets.map(\.bank) == [0, 0, 128])
    #expect(bank.presets.map(\.program) == [0, 1, 0])
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000)
    for (index, hz) in [440.0, 880.0, 440.0].enumerated() {
        let p = bank.presets[index]
        s.reset()
        try #require(s.select(bank: p.bank, program: p.program))
        s.send([0xb0, 7, 127, 10, 64, 11, 127, 0x90, 69, 127])
        _ = s.render(frames: 500)
        let block = s.render(frames: 4400)
        #expect(abs(frequency(block) - hz) < 1)
        let expected = Float(0.5 * 0.5 / sqrt(2.0))
        let tolerance: Float = index == 1 ? 0.0006 : 0.0001
        #expect(abs(peak(block) - expected) < tolerance)
        #expect(abs(peak(block, channel: 1) - expected) < tolerance)
        var mix = [Int32](repeating: 0, count: 8800)
        mix.withUnsafeMutableBufferPointer { s.mix(into: $0) }
        #expect(abs(Float(mix.max()!) - 32768 * expected) < 32768 * tolerance + 1)
    }
}

@Test func testBankIsReproducibleAndRefusesToReplaceFiles() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
    defer { try? FileManager.default.removeItem(at: url) }
    try TestSoundFont.write(to: url)
    #expect(try Data(contentsOf: url) == TestSoundFont.data())
    let marker = Data("existing".utf8)
    try marker.write(to: url)
    #expect(throws: (any Error).self) { try TestSoundFont.write(to: url) }
    #expect(throws: (any Error).self) { try TestSoundFont.write(to: url, name: "Other") }
    #expect(try Data(contentsOf: url) == marker)
}

@Test func namedTestBanksKeepTheSameSamplesAndIdentifyTheReplacement() throws {
    let original: () -> Data = TestSoundFont.data
    let writeOriginal: (URL) throws -> Void = TestSoundFont.write
    let a = original()
    #expect(a == TestSoundFont.data(name: "Neiro Sine"))
    let b = TestSoundFont.data(name: "Second Set")
    #expect(a.count == b.count && a != b)
    let sdta = try #require(a.range(of: Data("sdta".utf8)))
    #expect(a[sdta.lowerBound...] == b[sdta.lowerBound...])

    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeOriginal(url)
    let first = try SoundFont(url: url, storage: .copy)
    try FileManager.default.removeItem(at: url)
    try TestSoundFont.write(to: url, name: "Second Set")
    let second = try SoundFont(url: url)
    #expect(first.name == "Neiro Sine" && second.name == "Second Set")
    #expect(first.presets == second.presets)
    #expect(try Data(contentsOf: url) == b)
    let lhs = try Synthesizer(soundFont: first), rhs = try Synthesizer(soundFont: second)
    for s in [lhs, rhs] { s.send([0x90, 69, 127]) }
    #expect(lhs.render(frames: 2048) == rhs.render(frames: 2048))
}

@Test func generatedBankNamesAreEvenTerminatedAndReadableThroughC() throws {
    let long = String(repeating: "X", count: 255)
    let almostFull = String(repeating: "x", count: 250)
    let cases = [
        ("", "Neiro Sine"), ("   ", "Neiro Sine"), ("A", "A"), ("AB", "AB"),
        ("  Case A  ", "  Case A"), ("a\0b", "a\\u{0}b"), ("音色", "\\u{97F3}\\u{8272}"),
        ("\n🎵", "\\u{A}\\u{1F3B5}"), (almostFull + "音", almostFull),
        (almostFull + "\0", almostFull + "\\u{0}"), (long, long), (long + "overflow", long)
    ]
    for (requested, expected) in cases {
        let file = TestSoundFont.data(name: requested)
        let field = try #require(file.range(of: Data("INAM".utf8))).upperBound
        let n = file[field..<(field + 4)].reversed().reduce(0) { $0 * 256 + Int($1) }
        try #require(n <= 256 && n.isMultiple(of: 2))
        let start = field + 4
        let payload = Data(expected.utf8) + Data(count: expected.utf8.count.isMultiple(of: 2) ? 2 : 1)
        #expect(file[start..<(start + n)] == payload)
        #expect(file[(start + n)..<(start + n + 4)] == Data("LIST".utf8))
        let handle = file.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) }
        let bank = try #require(handle)
        defer { neiro_bank_free(bank) }
        #expect(String(cString: neiro_bank_name(bank)) == expected)
    }
}
