// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

@Test func gmInventoryUsesRawKeysAndVelocityIntersections() throws {
    let lower = Fixture.Zone(generators: [(43, 35 | (44 << 8)), (44, 1 | (59 << 8)), (41, 0)])
    let upper = Fixture.Zone(generators: [(43, 46 | (81 << 8)), (44, 60 | (127 << 8)), (41, 0)])
    let kit = Fixture.Patch(name: "Split", bank: 128, program: 0, zones: [lower, upper])
    let data = Fixture.sf2(patches: [Fixture.piano, Fixture.high, kit, Wire.patch(1, 2, "Variation"),
                                     Wire.patch(128, 8, "Full kit")])
    let drum = SoundFontAddress(bank: 128, program: 0)
    let bank = try Fixture.bank(data)
    let coverage = bank.generalMIDICoverage
    #expect(coverage.programCount == 2)
    #expect(coverage.missingPrograms == Array(UInt8(2)...127))
    #expect(coverage.percussionKeyCount == 46 && coverage.missingPercussionKeys == [45])
    #expect(bank.hasRegion(at: drum))
    #expect(bank.hasRegion(at: drum, key: 35, velocity: 1))
    #expect(bank.hasRegion(at: drum, key: 81, velocity: 127))
    #expect(bank.hasRegion(at: drum, velocity: 72))
    #expect(!bank.hasRegion(at: drum, key: 46, velocity: 59))
    #expect(!bank.hasRegion(at: drum, key: 44, velocity: 60))
    #expect(!bank.hasRegion(at: drum, key: 128))
    #expect(!bank.hasRegion(at: drum, velocity: 0))
    #expect(!bank.hasRegion(at: drum, velocity: 255))
    #expect(!bank.hasRegion(at: .init(bank: 0, program: 2)))
    let ready = try bank.preparing([drum])
    #expect(ready.generalMIDICoverage.missingPercussionKeys == [45])
    #expect(ready.generalMIDICoverage.programCount == 0)
    try data.withUnsafeBytes { bytes in
        let ptr = try #require(neiro_bank_open_memory(bytes.baseAddress, bytes.count, nil))
        defer { neiro_bank_free(ptr) }
        #expect(neiro_bank_has_region(nil, 0, 0, 60, 99) == 0)
        #expect(neiro_bank_has_region(ptr, 128, 0, -1, -1) == 1)
        #expect(neiro_bank_has_region(ptr, 128, 0, -2, 127) == 0)
        #expect(neiro_bank_has_region(ptr, 128, 0, 81, .min) == 0)
        #expect(neiro_bank_has_region(ptr, 128, 0, .max, .max) == 0)
    }
}

@Test func gmInventoryRequiresStandardKitAndAll128Programs() throws {
    let patches = (0..<128).map { Wire.patch(0, $0, "Program") }
    let blank = try Fixture.bank(Fixture.sf2(patches: patches))
    #expect(blank.generalMIDICoverage.missingPercussionKeys == Array(UInt8(35)...81))
    let bank = try Fixture.bank(Fixture.sf2(patches: patches + [Fixture.drum]))
    let coverage = bank.generalMIDICoverage
    #expect(coverage.programCount == 128)
    #expect(coverage.percussionKeyCount == 47)
    #expect(coverage.missingPrograms.isEmpty && coverage.missingPercussionKeys.isEmpty)
}

/// Opt in only for a bank expected to cover General MIDI. Check the
/// rendered samples as well as the MIDI address. No audio file is created.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_GM_SF2"] != nil))
func externalGeneralMIDISoundSet() throws {
    let path = try #require(ProcessInfo.processInfo.environment["NEIRO_GM_SF2"])
    let bank = try SoundFont(url: URL(fileURLWithPath: path))
    let report = bank.generalMIDICoverage
    try #require(report.missingPrograms.isEmpty && report.missingPercussionKeys.isEmpty)
    let synth = try Synthesizer(soundFont: bank, configuration: .init(profile: .gm))
    var pcm = [Float](repeating: 0, count: 4096)
    func probe(_ program: UInt8, _ key: UInt8, _ velocity: UInt8, percussion: Bool) throws -> Bool {
        let channel: UInt8 = percussion ? 9 : 0
        let target = SoundFontAddress(bank: percussion ? 128 : 0, program: UInt16(program))
        guard bank.hasRegion(at: target, key: key, velocity: velocity) else { return false }
        synth.reset()
        synth.send([0xc0 | channel, program, 0x90 | channel, key, velocity])
        try #require(synth.selection(channel: channel)?.target == target)
        var found = false
        for _ in 0..<12 {
            pcm.withUnsafeMutableBufferPointer { synth.render(into: $0) }
            for value in pcm {
                if !value.isFinite { throw NeiroError.output("Nonfinite PCM at \(target), key \(key)") }
                if abs(value) > 0.000001 { found = true }
            }
        }
        return found
    }
    for v: UInt8 in [40, 100, 127] {
        for pc in UInt8(0)...127 {
            var sounded = false
            for key: UInt8 in [60, 72, 48, 84, 36, 24, 96] {
                if try probe(pc, key, v, percussion: false) { sounded = true; break }
            }
            #expect(sounded, "Silent GM program \(pc), velocity \(v)")
        }
        for key in UInt8(35)...81 {
            let sounded = try probe(0, key, v, percussion: true)
            #expect(sounded, "Silent GM percussion key \(key), velocity \(v)")
        }
    }
}
