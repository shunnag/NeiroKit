// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let piano = SoundFontAddress(bank: 0, program: 0)
private let gs = SoundFontAddress(bank: 8, program: 107)
private let xg = SoundFontAddress(bank: 96, program: 107)
private let gm = SoundFontAddress(bank: 0, program: 107)
private let gm2: [UInt8] = [0xf0, 0x7e, 0x7f, 9, 3, 0xf7]

private func donor() throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3, patches: [Wire.patch(0, 0, "Taisho Koto")]))
}

private func mixed() throws -> SoundFont {
    let base = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 107, "Koto")]))
    return try base.importing(presets: [SoundFontImport(source: piano, destination: xg),
                                        SoundFontImport(source: piano, destination: gs)],
                             from: donor(), maximumSampleBytes: 400)
}

private func tone(_ bank: SoundFont, at address: SoundFontAddress) throws -> [Float] {
    let s = try Synthesizer(soundFont: bank)
    try #require(s.select(bank: address.bank, program: address.program))
    s.send([0x90, 65, 100])
    let pcm = s.render(frames: 1024)
    try #require(peak(pcm) > 0)
    return pcm
}

@Test func destinationImportKeepsTheBasePianoAndImportsOnlyTheRequestedAddresses() throws {
    let result = try mixed()
    #expect(result.presets.map(\.name) == ["Test Sine", "Koto", "Taisho Koto", "Taisho Koto"])
    #expect(result.decodedSampleBytes == 400)
    #expect(result.bitDepth == 24)
    #expect(try tone(result, at: piano) == tone(Fixture.bank(), at: piano))
    #expect(try tone(result, at: gs) == tone(donor(), at: piano))
    #expect(try tone(result, at: xg) == tone(donor(), at: piano))
}

@Test func destinationImportReclassifiesAliasesAndRetainsCapitalTone() throws {
    let font = try mixed()
    let s = try Synthesizer(soundFont: font)
    s.send(gm2 + Wire.select(121, 1, 107))
    #expect(s.selection()?.target == gs)
    #expect(s.selection()?.resolution == .alias)
    s.send(Wire.select(121, 0, 107))
    #expect(s.selection()?.target == gm)
    s.send(Wire.gsReset + Wire.select(8, 0, 107))
    #expect(s.selection()?.target == gs)
    s.send(Wire.xgOn + Wire.select(0, 96, 107))
    #expect(s.selection()?.target == xg)
}


@Test func destinationImportSyntaxSupportsShorthandAndRejectsConflictingTargets() throws {
    let entries = try SoundFontImport.parseList(" 0:0 =8:107, 0 :0 = 96:107, 8:107=0:0,\n0:107, 0:0=8:107")
    #expect(entries == [
        .init(source: piano, destination: gs), .init(source: piano, destination: xg),
        .init(source: gs, destination: piano), .init(source: gm, destination: gm)
    ])
    #expect(try JSONDecoder().decode([SoundFontImport].self, from: JSONEncoder().encode(entries)) == entries)
    #expect(try SoundFontImport.parseList("0:1, 128:2, 0:1").map(\.source) ==
            SoundFontAddress.parseList("0:1, 128:2"))
    #expect(throws: NeiroError.self) { try SoundFontAddress.parseList("0:0=1:2") }
    for text in ["", ",0:0", "0:0=", "0:0==1:0", "=2:0", "0:0=0:0=1:1", "1:2=3:4,3:4",
                 "65536:0=0:0", "1:2=65536:0", "1:2=3:65536", "4:5=-1:1", "1:1=2:3,0:0=2:3"] {
        #expect(throws: NeiroError.self) { try SoundFontImport.parseList(text) }
    }
    let tooMany = String(repeating: "0:0,", count: 65_536) + "0:0"
    #expect(throws: NeiroError.self) { try SoundFontImport.parseList(tooMany) }
}

@Test func destinationImportSharesDecodedSamplesAcrossCopiesAndRepreparation() throws {
    let original = try Fixture.bank().preparing([piano])
    let list = try SoundFontImport.parseList("0:0=8:107,0:0=96:107,0:0=15489:107")
    weak var released: SoundFont?
    let mix = try Fixture.withFile(Fixture.sf2(depth: 24, cycles: 3)) { url in
        let d = try SoundFont(url: url)
        released = d
        #expect(throws: NeiroError.self) { try original.importing(presets: list, from: d, maximumSampleBytes: 799) }
        return try original.importing(presets: list + list, from: d, maximumSampleBytes: 800)
    }
    #expect(released == nil)
    let destinations = list.map(\.destination)
    #expect(mix.presets.count == 4 && mix.preparedSampleBytes == 800)
    #expect(try mix.requiredSampleBytes(for: destinations) == 400)
    let ready = try mix.preparing([piano] + destinations, maximumSampleBytes: 800)
    #expect(ready.preparedSampleBytes == 800)
    for key in destinations {
        #expect(try tone(ready, at: key) == tone(donor(), at: piano))
    }
    #expect(try tone(original, at: piano) == tone(ready, at: piano))
}

@Test func destinationImportSwapsSimultaneouslyAndRejectsInvalidRequests() throws {
    let b = try Fixture.bank()
    let other = SoundFontAddress(bank: 0, program: 1)
    let entries = try SoundFontImport.parseList("0:1=0:0,0:0=0:1")
    let result = try b.importing(presets: entries, from: b)
    #expect(result.presets.count == b.presets.count)
    #expect(try tone(result, at: piano) == tone(b, at: other))
    #expect(try tone(result, at: other) == tone(b, at: piano))
    let conflicts: [SoundFontImport] = [.init(source: piano, destination: piano), entries[0]]
    let absent: [SoundFontImport] = [.init(source: gs, destination: piano)]
    for list in [[], conflicts, absent, Array(repeating: entries[0], count: 65_537)] {
        #expect(throws: NeiroError.self) { try b.importing(presets: list, from: b) }
    }
    for limit in [0, -1] {
        #expect(throws: NeiroError.self) { try b.importing(presets: entries, from: b, maximumSampleBytes: limit) }
    }
    #expect(b.decodedSampleBytes == 0)
}

@Test func destinationImportSupportsLiveSelectionAndRestoredMIDIState() throws {
    let source = try mixed()
    let events: [MIDIFile.Event] = [gm2, Wire.select(121, 1, 107), [0x90, 65, 100],
                                    Wire.xgOn, Wire.select(0, 96, 107), [0x90, 65, 100]].map {
        .init(time: 0, bytes: $0, port: 0)
    }
    let file = try MIDIFile(events: events, duration: 0.3)
    let required = try source.requiredPresets(for: file)
    #expect(required.contains(gs) && required.contains(xg))
    let ready = try source.preparing(for: file, maximumSampleBytes: 800)
    for (system, msb, lsb, address) in [(gm2, UInt8(121), UInt8(1), gs), (Wire.xgOn, 0, 96, xg)] {
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
        let ref = try Synthesizer(soundFont: source, sampleRate: 48_000)
        ref.send(system + Wire.select(msb, lsb, 107) + [0x90, 65, 100])
        #expect(ref.selection()?.target == address)
        #expect(live.sendSystemExclusive(system))
        #expect(live.send(0xb0, 0, msb))
        #expect(live.send(0xb0, 32, lsb))
        #expect(live.send(0xc0, 107))
        #expect(live.send(0x90, 65, 100))
        for n in [1, 63, 128, 511] {
            var actual = [Float](repeating: .nan, count: n * 2)
            actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
            #expect(actual == ref.render(frames: n))
            if n > 64 { #expect(peak(actual) > 0) }
        }
        let copy = try Synthesizer(soundFont: ready, sampleRate: 48_000)
        let saved = try ref.snapshot()
        try copy.restore(saved)
        #expect(copy.selection()?.target == address)
        #expect(try copy.snapshot() == saved)
        // Only MIDI state survives. A new Note On starts the restored program.
        #expect(copy.activeVoices == 0 && peak(copy.render(frames: 64)) == 0)
        let reference = try Synthesizer(soundFont: source, sampleRate: 48_000)
        reference.send(system + Wire.select(msb, lsb, 107))
        for s in [copy, reference] { s.send([0x90, 65, 100]) }
        let pcm = reference.render(frames: 257)
        #expect(peak(pcm) > 0 && copy.render(frames: 257) == pcm)
        #expect(live.overruns == 0)
    }
}


@Test func destinationImportCInterfacesValidateAndRetainBothSamples() throws {
    func make(_ data: Data) throws -> OpaquePointer {
        try #require(data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    }
    let from = NeiroPresetAddress(bank: 0, program: 0)
    let to = NeiroPresetAddress(bank: 8, program: 107)
    func build() throws -> OpaquePointer {
        let base = try make(Fixture.sf2())
        defer { neiro_bank_free(base) }
        let donor = try make(Fixture.sf2(depth: 24, cycles: 3))
        defer { neiro_bank_free(donor) }
        var entry = NeiroPresetImport(source: from, destination: to)
        var info = NeiroErrorInfo()
        #expect(neiro_bank_import_mapped_presets(nil, donor, &entry, 1, 400, &info) == nil)
        #expect(neiro_bank_import_mapped_presets(base, nil, &entry, 1, 400, &info) == nil)
        #expect(neiro_bank_import_mapped_presets(base, donor, nil, 1, 400, &info) == nil)
        #expect(neiro_bank_import_mapped_presets(base, donor, &entry, 0, 400, &info) == nil)
        #expect(neiro_bank_import_mapped_presets(base, donor, &entry, 65_537, 400, &info) == nil)
        #expect(neiro_bank_import_mapped_presets(base, donor, &entry, 1, 0, &info) == nil)
        #expect(info.code == NEIRO_ERROR_ARGUMENT)
        let bad = [entry, NeiroPresetImport(source: .init(bank: 0, program: 1), destination: to)]
        #expect(neiro_bank_import_mapped_presets(base, donor, bad, 2, 800, &info) == nil)
        #expect(info.code == NEIRO_ERROR_ARGUMENT)
        var missing = NeiroPresetImport(source: to, destination: from)
        #expect(neiro_bank_import_mapped_presets(base, donor, &missing, 1, 400, &info) == nil)
        #expect(info.code == NEIRO_ERROR_MISSING_PRESET)
        #expect(neiro_bank_import_mapped_presets(base, donor, &entry, 1, 399, &info) == nil)
        #expect(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let result = try #require(neiro_bank_import_mapped_presets(base, donor, &entry, 1, 400, &info))
        #expect(info.code == NEIRO_OK)
        return result
    }
    let bank = try build()
    defer { neiro_bank_free(bank) }
    #expect(neiro_bank_preset_count(bank) == 4 && neiro_bank_decoded_bytes(bank) == 400)
    let synth = try #require(neiro_synth_create(bank, 48_000, 16))
    defer { neiro_synth_free(synth) }
    for key in [from, to] {
        neiro_synth_reset(synth)
        try #require(neiro_synth_select(synth, 0, UInt32(key.bank), UInt32(key.program)) == 1)
        let message: [UInt8] = [0x90, 65, 100]
        neiro_synth_send(synth, message, message.count)
        var samples = [Float](repeating: .nan, count: 2048)
        neiro_synth_render(synth, &samples, 1024)
        let original = try key.bank == 0 ? Fixture.bank() : donor()
        #expect(try samples == tone(original, at: piano))
    }
}

@Test func destinationImportPreservesGroupedRegionsAndVelocityGaps() throws {
    let zones = (23...88).map { key in
        Fixture.Zone(generators: [(43, key * 257), (44, (127 << 8) | 64)] + Fixture.base + [(53, key % 2)])
    }
    let source = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano], zones: zones))
    let imports = try SoundFontImport.parseList("0:0=128:16,0:0=7:3")
    let result = try Fixture.bank().importing(presets: imports, from: source)
    let ready = try result.preparing(imports.map(\.destination), maximumSampleBytes: 800)
    for address in imports.map(\.destination) {
        for bank in [result, ready] {
            for k in [UInt8(22), 23, 64, 86, 87, 88, 89] {
                #expect(!bank.hasRegion(at: address, key: k, velocity: 63))
                #expect(bank.hasRegion(at: address, key: k, velocity: 64) == (23...88).contains(k))
            }
            #expect(try tone(bank, at: address) == tone(source, at: piano))
        }
    }
    let tooMany = (0..<8_000).map { SoundFontImport(source: piano,
                                                   destination: .init(bank: UInt16($0), program: 1)) }
    #expect(throws: NeiroError.self) { try result.importing(presets: tooMany, from: source) }
}
