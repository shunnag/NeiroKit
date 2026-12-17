// SPDX-License-Identifier: MIT
import Foundation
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
    #expect(try Data(contentsOf: url) == marker)
}
