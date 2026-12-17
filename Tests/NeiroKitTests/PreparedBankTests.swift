// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let first = SoundFontAddress(bank: 0, program: 0)
private let second = SoundFontAddress(bank: 0, program: 1)

@Test func preparedPresetsShareOverlappingSamples() throws {
    for depth in [16, 24] {
        let data = Fixture.sf2(depth: depth, zones: [
            .init(generators: Fixture.base + [(1, -17), (53, 0)]),
            .init(generators: Fixture.base + [(0, 39), (53, 0)]),
            .init(generators: Fixture.base + [(0, 11), (1, -29), (53, 0)]),
            .init(generators: Fixture.base + [(53, 1)])
        ])
        let original = try Fixture.bank(data)
        #expect(original.preparedSampleBytes == 0)
        #expect(throws: NeiroError.self) {
            try original.preparing([first], maximumSampleBytes: 799)
        }
        let both = try original.preparing([second, first, second], maximumSampleBytes: 800)
        #expect(both.presets == Array(original.presets.prefix(2)))
        #expect(both.storage == .copy)
        #expect(both.bitDepth == depth)
        #expect(both.preparedSampleBytes == 800)
        let again = try both.preparing([second])
        #expect(again.preparedSampleBytes == 800)
        #expect(again.presets == [original.presets[1]])
        let ref = try Synthesizer(soundFont: original)
        let ready = try Synthesizer(soundFont: again)
        #expect(!ready.select(bank: 0, program: 0))
        for key: UInt8 in [27, 60, 72, 94] {
            for synth in [ref, ready] {
                try #require(synth.select(bank: 0, program: 1))
                synth.send([0x90, key, 100])
            }
            let expected = ref.render(frames: 4097)
            #expect(peak(expected) > 0)
            #expect(ready.render(frames: 4097) == expected)
        }
    }
}

@Test func preparedBankNoLongerNeedsItsMappedSource() throws {
    let data = Fixture.sf2(depth: 24)
    let prepared = try Fixture.withFile(data) { url in
        let result = try SoundFont(url: url).preparing([first])
        try Data().write(to: url)
        return result
    }
    let ref = try Fixture.synth(data)
    let ready = try Synthesizer(soundFont: prepared, sampleRate: 44_000)
    for s in [ref, ready] { s.send([0x90, 69, 127]) }
    #expect(ready.render(frames: 4_096) == ref.render(frames: 4_096))
}

@Test func preparationRejectsInvalidRequestsBeforeLoadingSamples() throws {
    let data = Fixture.sf2()
    let source = try #require(data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(source) }
    var info = NeiroErrorInfo()
    var valid = NeiroPresetAddress(bank: 0, program: 1)
    var missing = NeiroPresetAddress(bank: 2, program: 1)
    #expect(neiro_bank_prepared_bytes(nil) == 0)
    #expect(neiro_bank_prepare(nil, &valid, 1, 400, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_bank_prepare(source, nil, 0, 400, &info) == nil)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_bank_prepare(source, &missing, 1, 400, &info) == nil)
    #expect(info.code == NEIRO_ERROR_MISSING_PRESET)
    #expect(neiro_bank_prepare(source, &valid, 1, 399, &info) == nil)
    #expect(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
    let ready = try #require(neiro_bank_prepare(source, &valid, 1, 400, &info))
    defer { neiro_bank_free(ready) }
    #expect(neiro_bank_prepared_bytes(ready) == 400)
    #expect(info.code == NEIRO_OK)
    let swift = try Fixture.bank()
    #expect(throws: NeiroError.self) { try swift.preparing([]) }
    #expect(throws: NeiroError.self) { try swift.preparing([first], maximumSampleBytes: -1) }
    #expect(throws: NeiroError.self) { try swift.preparing([.init(bank: 2, program: 1)]) }
}

@Test func preparedRegionMasksKeepSF2OrderAndInclusiveRanges() throws {
    // Overlap key and velocity ranges across the 63/64 and 127/128 boundaries.
    // Different tuning makes both layer order and voice stealing observable.
    var zones: [Fixture.Zone] = []
    for index in 0..<141 {
        let key = index * 37 % 128
        let velocity = (index * 13) % 128
        let ranges: [Fixture.Generator] = [
            (43, key | (min(127, key + 17) << 8)),
            (44, velocity | (min(127, velocity + 64) << 8))
        ]
        zones.append(.init(generators: ranges + Fixture.base + [(52, index - 70), (53, index % 2)]))
    }
    let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: zones))
    let copy = try bank.preparing([first]).preparing([first])
    for limit in [2, 32] {
        let source = try Synthesizer(soundFont: bank, polyphony: limit)
        let prepared = try Synthesizer(soundFont: copy, polyphony: limit)
        for key in UInt8(0)...127 {
            for velocity: UInt8 in [1, 63, 64, 127] {
                for synth in [source, prepared] {
                    synth.send([0xb0, 120, 0, 0x90, key, velocity])
                }
                #expect(source.activeVoices == prepared.activeVoices)
                let expected = source.render(frames: 33)
                #expect(prepared.render(frames: 33) == expected)
            }
        }
    }
}
