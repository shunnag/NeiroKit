// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let note: [UInt8] = [0x90, 69, 127]

private func makeSynth(_ bank: OpaquePointer?) throws -> OpaquePointer {
    let source = try #require(bank)
    defer { neiro_bank_free(source) }
    return try #require(neiro_synth_create(source, 44_000, 8))
}

private func samples(_ synth: OpaquePointer) -> [Float] {
    var result = [Float](repeating: .nan, count: 4_096)
    neiro_synth_send(synth, note, note.count)
    neiro_synth_render(synth, &result, 2_048)
    return result
}

@Test func copiedBanksOutliveFileDescriptorPathAndSourceBytes() throws {
    var data = Fixture.sf2(depth: 24)
    let reference = try Fixture.synth(data)
    reference.send(note)
    let expected = reference.render(frames: 2_048)
    #expect(peak(expected) > 0.1)
    let bufferSynth = try data.withUnsafeBytes { bytes in
        try makeSynth(neiro_bank_open_memory(bytes.baseAddress, bytes.count, nil))
    }
    defer { neiro_synth_free(bufferSynth) }
    try Fixture.withFile(data) { url in
        let file = try FileHandle(forUpdating: url)
        try file.seek(toOffset: 23)
        var info = NeiroErrorInfo()
        let descriptorSynth = try makeSynth(neiro_bank_open_fd(file.fileDescriptor, NEIRO_BANK_COPY.rawValue, &info))
        defer { neiro_synth_free(descriptorSynth) }
        #expect(info.code == NEIRO_OK)
        #expect(try file.offset() == 23)
        let pathSynth = try makeSynth(neiro_bank_open_ex(url.path, NEIRO_BANK_COPY.rawValue, &info))
        defer { neiro_synth_free(pathSynth) }
        var ref = try SoundFontReference(url: url)
        let swiftBank = try ref.open(storage: .copy)
        #expect(swiftBank.storage == .copy)
        try file.truncate(atOffset: 0)
        try file.close()
        try FileManager.default.removeItem(at: url)
        data.resetBytes(in: data.indices)
        let swift = try Synthesizer(soundFont: swiftBank, sampleRate: 44_000)
        swift.send(note)
        #expect(swift.render(frames: 2_048) == expected)
        #expect(samples(descriptorSynth) == expected)
        #expect(samples(pathSynth) == expected)
        #expect(samples(bufferSynth) == expected)
    }
}

@Test func mappedDescriptorIsBorrowedAndDefaultStorageIsUnchanged() throws {
    try Fixture.withFile(Fixture.sf2()) { url in
        let file = try FileHandle(forReadingFrom: url)
        try file.seek(toOffset: 19)
        let synth = try makeSynth(neiro_bank_open_fd(file.fileDescriptor, NEIRO_BANK_MAPPED.rawValue, nil))
        defer { neiro_synth_free(synth) }
        #expect(try file.offset() == 19)
        try file.close()
        let bank = try SoundFont(url: url)
        #expect(bank.storage == .mapped)
        let control = try Synthesizer(soundFont: bank, sampleRate: 44_000)
        control.send(note)
        #expect(samples(synth) == control.render(frames: 2048))
    }
}

@Test func bankErrorCodesDistinguishFormatsAndResetOnSuccess() throws {
    var info = NeiroErrorInfo()
    #expect(neiro_bank_open_ex(nil, 0, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_bank_open_ex("/no-such-directory/absent.sf2", 0, &info) == nil)
    #expect(info.code == NEIRO_ERROR_IO)
    #expect(neiro_bank_open_fd(-1, 0, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_bank_open_memory(nil, 100, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    func check(_ data: Data, _ code: NeiroErrorCode) {
        let result = data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, &info) }
        defer { neiro_bank_free(result) }
        #expect(result == nil)
        #expect(info.code == code)
        #expect(info.message.0 != 0)
    }
    let data = Fixture.sf2()
    check(Data("RIFFxxxxWAVE".utf8), NEIRO_ERROR_NOT_SF2)
    check(Data([0x50, 0x4b, 3, 4]), NEIRO_ERROR_UNSUPPORTED)
    check(Data([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]), NEIRO_ERROR_UNSUPPORTED)
    check(data.prefix(9), NEIRO_ERROR_CORRUPT)
    check(data.dropLast(), NEIRO_ERROR_CORRUPT)
    var sf3 = data
    let version = try #require(sf3.range(of: Data("ifil".utf8)))
    sf3[version.upperBound + 4] = 3
    check(sf3, NEIRO_ERROR_UNSUPPORTED)
    var compressed = data
    let shdr = try #require(compressed.range(of: Data("shdr".utf8)))
    compressed[shdr.upperBound + 4 + 44] |= 0x10
    check(compressed, NEIRO_ERROR_UNSUPPORTED)
    let bank = data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, &info) }
    defer { neiro_bank_free(bank) }
    #expect(bank != nil && info.code == NEIRO_OK)
    #expect(info.message.0 == 0)
    #expect(info.rule_index == -1)
}

@Test func creationAndMappingRejectInvalidInputWithoutLosingSound() throws {
    var info = NeiroErrorInfo()
    let data = Fixture.sf2()
    let bank = try #require(data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(bank) }
    #expect(neiro_synth_create_ex(bank, .nan, 8, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_synth_create_ex(bank, 44_100, 0, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    let synth = try #require(neiro_synth_create_ex(bank, 44_100, 8, &info))
    defer { neiro_synth_free(synth) }
    #expect(info.code == NEIRO_OK)
    neiro_synth_send(synth, note, note.count)
    #expect(neiro_synth_configure_ex(synth, 255, 0, nil, 0, &info) == 0)
    #expect(info.code == NEIRO_ERROR_PROFILE && info.rule_index == -1)
    #expect(neiro_synth_configure_ex(synth, 0, 16, nil, 0, &info) == 0)
    #expect(info.code == NEIRO_ERROR_DEVICE)
    #expect(neiro_synth_configure_ex(synth, 0, 0, nil, 1, &info) == 0)
    #expect(info.code == NEIRO_ERROR_RULE)
    var rules = [NeiroMappingRule(), NeiroMappingRule(), NeiroMappingRule()]
    rules[0].program = 7
    rules[1].program = 1
    rules[2].program = 128
    func apply() -> Int32 { neiro_synth_configure_ex(synth, 0, 0, rules, rules.count, &info) }
    #expect(apply() == 0)
    #expect(info.code == NEIRO_ERROR_RULE && info.rule_index == 2)
    rules[2].program = 7
    #expect(apply() == 0)
    #expect(info.code == NEIRO_ERROR_DUPLICATE_RULE && info.rule_index == 2)
    rules[2].program = 0
    rules[1].preset = 99
    #expect(apply() == 0)
    #expect(info.code == NEIRO_ERROR_MISSING_PRESET && info.rule_index == 1)
    #expect(neiro_synth_active_voices(synth) == 1)
    rules[1].preset = 0
    #expect(apply() == 1)
    #expect(info.code == NEIRO_OK && info.rule_index == -1)
    #expect(neiro_synth_active_voices(synth) == 0)
}
