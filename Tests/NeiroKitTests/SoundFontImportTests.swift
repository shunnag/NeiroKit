// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let fundamental = SoundFontAddress(bank: 0, program: 0)
private let octave = SoundFontAddress(bank: 0, program: 1)
private let third = SoundFontAddress(bank: 8, program: 3)
private let importedVoice = Wire.patch(8, 3, "Third")
private let inputs: [UInt8] = [0xb0, 91, 0, 0x90, 69, 110, 72, 64]

private func renderPreset(_ bank: SoundFont, _ address: SoundFontAddress) throws -> [Float] {
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000)
    try #require(s.select(bank: address.bank, program: address.program))
    s.send(inputs)
    let out = s.render(frames: 2_048)
    try #require(peak(out) > 0)
    return out
}

@Test func importedPresetsReplaceOnlyRequestedAddressesAndKeepFilesIndependent() throws {
    let primary = try Fixture.bank()
    let other = try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3, patches: [
        Wire.patch(0, 1, "Alternate"), importedVoice, Wire.patch(0, 99, "Skip"), Wire.patch(0, 0, "Also skip")
    ]))
    let combined = try primary.importing([third, octave, octave], from: other, maximumSampleBytes: 400)
    #expect(primary.decodedSampleBytes == 0 && other.decodedSampleBytes == 0)
    #expect(combined.url == primary.url && combined.name == primary.name)
    #expect(combined.storage == .mapped && combined.bitDepth == 24)
    #expect(combined.decodedSampleBytes == 400 && combined.preparedSampleBytes == 0)
    #expect(combined.presets.map(\.name) == ["Test Sine", "Alternate", "Third", "Test Drum"])
    #expect(!primary.hasRegion(at: third) && !combined.hasRegion(at: .init(bank: 0, program: 99)))
    #expect(try renderPreset(primary, fundamental) == renderPreset(combined, fundamental))
    #expect(try renderPreset(other, octave) == renderPreset(combined, octave))
    #expect(try renderPreset(other, third) == renderPreset(combined, third))
    #expect(try renderPreset(primary, octave) != renderPreset(combined, octave))
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: combined, sampleRate: 48_000) }
}

@Test func importedSampleOffsetsDoNotAliasInsideARepreparedBank() throws {
    for depth in [16, 24] {
        let a = try Fixture.bank(Fixture.sf2(depth: depth))
        let b = try Fixture.bank(Fixture.sf2(depth: 40 - depth, cycles: 3, patches: [Fixture.high, importedVoice]))
        for decoded in [false, true] {
            let source = decoded ? try a.preparing([fundamental, octave]) : a
            let donor = decoded ? b : try b.preparing([octave, third])
            let combined = try source.importing([octave, third], from: donor)
            #expect(combined.decodedSampleBytes == (decoded ? 800 : 400))
            #expect(combined.preparedSampleBytes == (decoded ? 800 : 0))
            let all = [third, fundamental, octave]
            #expect(try combined.requiredSampleBytes(for: all) == 800)
            #expect(try combined.requiredSampleBytes(for: [octave, third]) == 400)
            #expect(throws: NeiroError.self) { try combined.preparing(all, maximumSampleBytes: 799) }
            let ready = try combined.preparing(all, maximumSampleBytes: 800)
            let again = try ready.preparing(all, maximumSampleBytes: 800)
            #expect(ready.preparedSampleBytes == 800 && again.preparedSampleBytes == 800)
            #expect(try again.preparing([third, octave]).decodedSampleBytes == 400)
            for p in all {
                let expected = try renderPreset(p == fundamental ? a : b, p)
                #expect(try renderPreset(combined, p) == expected)
                #expect(try renderPreset(ready, p) == expected)
                #expect(try renderPreset(again, p) == expected)
            }
        }
    }
}

@Test func importedPCMAccountsForRetainedPoolsAndCanBeCompacted() throws {
    let a = try Fixture.bank()
    let b = try Fixture.bank(Fixture.sf2(cycles: 2))
    let c = try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3))
    #expect(throws: NeiroError.self) { try a.importing([octave], from: b, maximumSampleBytes: 399) }
    let ab = try a.importing([octave], from: b, maximumSampleBytes: 400)
    #expect(throws: NeiroError.self) { try ab.importing([octave], from: c, maximumSampleBytes: 799) }
    let abc = try ab.importing([octave], from: c, maximumSampleBytes: 800)
    #expect(abc.decodedSampleBytes == 800)
    #expect(try abc.preparing([octave]).decodedSampleBytes == 400)
    #expect(try renderPreset(ab, octave) == renderPreset(b, octave))
    #expect(try renderPreset(abc, octave) == renderPreset(c, octave))
    for bad in [[], [third], [octave, third]] {
        #expect(throws: NeiroError.self) { try a.importing(bad, from: b) }
    }
    #expect(throws: NeiroError.self) { try a.importing([octave], from: b, maximumSampleBytes: 0) }
    #expect(throws: NeiroError.self) { try a.importing([octave], from: b, maximumSampleBytes: -1) }
    #expect(throws: NeiroError.self) { try a.importing(Array(repeating: octave, count: 65_537), from: b) }
}

@Test func importedPreparedSelectionsCanPlayWithoutKeepingTheDonorOpen() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.drum]))
    let effect = SoundFontAddress(bank: 64, program: 32)
    let patch = Wire.patch(64, 32, "SFX Rain")
    let bytes = Fixture.sf2(depth: 24, cycles: 3, patches: [patch, Fixture.piano])
    weak var released: SoundFont?
    let combined = try Fixture.withFile(bytes) { url in
        let donor = try SoundFont(url: url)
        released = donor
        return try bank.importing([effect], from: donor)
    }
    #expect(released == nil)
    let events: [MIDIFile.Event] = [Wire.xgOn, Wire.select(64, 0, 32), inputs].map {
        .init(time: 0, bytes: $0, port: 0)
    }
    let file = try MIDIFile(events: events, duration: 0.2)
    #expect(try combined.requiredPresets(for: file).contains(effect))
    let subset = try combined.preparing(for: file, maximumSampleBytes: 800)
    #expect(subset.storage == .copy && subset.preparedSampleBytes == 800)
    let live = try LiveInstrument(prepared: subset, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: Fixture.bank(bytes), sampleRate: 48_000)
    for event in events { ref.send(event.bytes) }
    #expect(live.sendSystemExclusive(Wire.xgOn))
    #expect(live.send(0xb0, 0, 64))
    #expect(live.send(0xb0, 32, 0))
    #expect(live.send(0xc0, 32))
    #expect(live.send(0xb0, 91, 0))
    #expect(live.send(0x90, 69, 110))
    #expect(live.send(0x90, 72, 64))
    for n in [1, 2, 63, 64, 513, 2_111] {
        var output = [Float](repeating: .nan, count: n * 2)
        output.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(output == ref.render(frames: n))
        if n > 64 { #expect(peak(output) > 0) }
    }
    #expect(live.overruns == 0)
}

@Test func importedBankLayoutIsRebuiltAndPreservedAfterPreparation() throws {
    let source = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(1, 122, "Unrelated")]))
    let donor = try Fixture.bank(Fixture.sf2(patches: [Wire.patch(1, 122, "Rain")]))
    let fx = SoundFontAddress(bank: 1, program: 122)
    let combined = try source.importing([fx], from: donor)
    for b in [source, combined, try combined.preparing([fx])] {
        let s = try Synthesizer(soundFont: b, configuration: .init(profile: .xg))
        s.send(Wire.select(64, 0, 32))
        if b === source {
            #expect(s.selection()?.target == nil)
        } else {
            #expect(s.selection()?.resolution == .fallback && s.selection()?.target == fx)
        }
    }
}

@Test func importedPresetsKeepOverlappingRangesAndModulatorRoutes() throws {
    let zones: [Fixture.Zone] = [
        .init(generators: Fixture.base + [(1, -15), (53, 0)], modulators: [[0x81, 48, 420, 0, 0]]),
        .init(generators: Fixture.base + [(0, 2), (1, -25), (53, 0)]),
        .init(generators: Fixture.base + [(0, 35), (53, 0)]),
        .init(generators: Fixture.base + [(53, 1)])
    ]
    let owner = try Fixture.withFile(Fixture.sf2()) { try SoundFont(url: $0, storage: .copy) }
    let donor = try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3, zones: zones))
    let combined = try owner.importing([octave], from: donor, maximumSampleBytes: 800)
    #expect(combined.storage == .copy && combined.preparedSampleBytes == 0 && combined.decodedSampleBytes == 800)
    let ready = try combined.preparing([fundamental, octave], maximumSampleBytes: 1_200)
    #expect(ready.preparedSampleBytes == 1_200)
    let ref = try Synthesizer(soundFont: donor)
    let test = try Synthesizer(soundFont: ready)
    for bytes: [UInt8] in [[0xc0, 1] + inputs, [0xb0, 1, 89], [0xb0, 1, 30], [0xe0, 0, 81], [0xb0, 123, 0]] {
        ref.send(bytes)
        test.send(bytes)
        #expect(test.render(frames: 475) == ref.render(frames: 475))
    }
}

@Test func importedCHandlesReportFailuresAndOutliveTheirSources() throws {
    let bytes = Fixture.sf2(depth: 24, cycles: 3)
    func create() throws -> OpaquePointer {
        let a = try #require(Fixture.sf2().withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
        defer { neiro_bank_free(a) }
        let b = try #require(bytes.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
        defer { neiro_bank_free(b) }
        var p = NeiroPresetAddress(bank: 0, program: 1)
        var info = NeiroErrorInfo()
        #expect(neiro_bank_decoded_bytes(nil) == 0)
        #expect(neiro_bank_import_presets(nil, b, &p, 1, 400, &info) == nil)
        #expect(neiro_bank_import_presets(a, nil, &p, 1, 400, &info) == nil)
        #expect(neiro_bank_import_presets(a, b, nil, 1, 400, &info) == nil)
        #expect(neiro_bank_import_presets(a, b, &p, 0, 400, &info) == nil)
        #expect(neiro_bank_import_presets(a, b, &p, 65_537, 400, &info) == nil)
        #expect(neiro_bank_import_presets(a, b, &p, 1, 0, &info) == nil)
        #expect(info.code == NEIRO_ERROR_ARGUMENT)
        #expect(neiro_bank_import_presets(a, b, &p, 1, 399, &info) == nil)
        #expect(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        var absent = NeiroPresetAddress(bank: 9, program: 91)
        #expect(neiro_bank_import_presets(a, b, &absent, 1, 400, &info) == nil)
        #expect(info.code == NEIRO_ERROR_MISSING_PRESET)
        let mix = try #require(neiro_bank_import_presets(a, b, &p, 1, 400, &info))
        defer { neiro_bank_free(mix) }
        #expect(info.code == NEIRO_OK)
        #expect(neiro_bank_decoded_bytes(mix) == 400 && neiro_bank_prepared_bytes(mix) == 0)
        #expect(neiro_bank_preset_count(mix) == 3)
        return try #require(neiro_synth_create(mix, 44_000, 16))
    }
    let handle = try create()
    defer { neiro_synth_free(handle) }
    for (pc, data): (UInt16, Data) in [(0, Fixture.sf2()), (1, bytes)] {
        neiro_synth_reset(handle)
        try #require(neiro_synth_select(handle, 0, 0, UInt32(pc)) == 1)
        neiro_synth_send(handle, inputs, inputs.count)
        var actual = [Float](repeating: .nan, count: 4_096)
        neiro_synth_render(handle, &actual, 2_048)
        #expect(try renderPreset(Fixture.bank(data), .init(bank: 0, program: pc)) == actual)
    }
}


@Test func soundFontAddressListPreservesOrderAndRejectsIncompleteSelections() throws {
    let drums = SoundFontAddress(bank: 128, program: 0)
    #expect(try SoundFontAddress.parseList(" 128:0, 0 : 0,\n8:3,\t128:0") == [drums, fundamental, third])
    #expect(try SoundFontAddress.parseList("000:001") == [octave])
    #expect(try SoundFontAddress.parseList("10496:20") == [.init(bank: 10496, program: 20)])
    for invalid in ["", " ", "0", "0:0,", ",0:1", "0:0,1", "-1:0", "0:+0", "0:1:2", "1:2,,3:4", "1 :",
                    "1:2 3:4", "65536:0", ":3", "0:65536", "0:2.0", "0:1,\n,2:3"] {
        #expect(throws: NeiroError.self) { try SoundFontAddress.parseList(invalid) }
    }
    let tooMany = String(repeating: "0:1,", count: 65_536) + "0:0"
    #expect(throws: NeiroError.self) { try SoundFontAddress.parseList(tooMany) }
}
