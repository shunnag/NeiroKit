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
        #expect(try original.requiredSampleBytes(for: [second, first, second]) == 800)
        #expect(original.preparedSampleBytes == 0)
        #expect(throws: NeiroError.self) {
            try original.preparing([first], maximumSampleBytes: 799)
        }
        let both = try original.preparing([second, first, second], maximumSampleBytes: 800)
        #expect(both.presets == Array(original.presets.prefix(2)))
        #expect(both.storage == .copy)
        #expect(both.bitDepth == depth)
        #expect(both.preparedSampleBytes == 800)
        #expect(try both.requiredSampleBytes(for: [second]) == 800)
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
    #expect(neiro_bank_required_sample_bytes(nil, &valid, 1, &info) == 0)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    #expect(neiro_bank_required_sample_bytes(source, nil, 1, &info) == 0)
    #expect(info.code == NEIRO_ERROR_ARGUMENT)
    for count in [0, 65_537] {
        #expect(neiro_bank_required_sample_bytes(source, &valid, count, &info) == 0)
        #expect(info.code == NEIRO_ERROR_ARGUMENT)
    }
    #expect(neiro_bank_required_sample_bytes(source, &missing, 1, &info) == 0)
    #expect(info.code == NEIRO_ERROR_MISSING_PRESET)
    #expect(neiro_bank_required_sample_bytes(source, &valid, 1, &info) == 400)
    #expect(info.code == NEIRO_OK)
    #expect(neiro_bank_decoded_bytes(source) == 0)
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

/// A live instrument may only need the resolved targets. Other patches whose
/// labels identified a mixed GM/GS/XG layout must not need to be decoded.
@Test func preparedSubsetsPreserveMapAliases() throws {
    let source = try Wire.combined()
    let requests: [(MIDIProfile, UInt8, UInt8, UInt8, UInt16, UInt16)] = [
        (.automatic, 8, 2, 3, 8, 0),
        (.sc88, 8, 2, 3, 8, 0),
        (.sc55Map, 8, 1, 3, 0, 3),
        (.sc55Map, 16, 1, 0, 2, 0),
        (.xg, 0, 64, 33, 2, 33)
    ]
    for (profile, msb, lsb, program, bank, preset) in requests {
        let config = MIDIConfiguration(profile: profile)
        let request = Wire.select(msb, lsb, program)
        let reference = try Synthesizer(soundFont: source, configuration: config)
        reference.send(request)
        let selected = try #require(reference.selection())
        let target = try #require(selected.target)
        #expect(target == SoundFontAddress(bank: bank, program: preset))
        #expect(selected.resolution == .alias)
        reference.send([0x90, 60, 100])
        let expected = reference.render(frames: 1024)
        #expect(peak(expected) > 0)
        let ready = try source.preparing([second, target])
        for subset in [ready, try ready.preparing([target])] {
            let synth = try Synthesizer(soundFont: subset, configuration: config)
            synth.send(request)
            #expect(synth.selection() == selected)
            let live = try LiveInstrument(prepared: subset, sampleRate: 48_000, configuration: config)
            try #require(live.send(0xb0, 0, msb))
            try #require(live.send(0xb0, 32, lsb))
            try #require(live.send(0xc0, program))
            try #require(live.send(0x90, 60, 100))
            var actual = [Float](repeating: .zero, count: expected.count)
            actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
            #expect(actual.elementsEqual(expected))
            #expect(live.overruns == 0)
        }
    }
}

@Test func filePreparationScansEscapesSplitSysExAndUnplayedRules() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Fixture.drum, Wire.patch(0, 4, "Rule"),
        Wire.patch(0, 6, "Unused"), Wire.patch(6, 125, "Train"), Wire.patch(126, 1, "XG SFX 2")
    ]))
    let mapped = SoundFontAddress(bank: 0, program: 4)
    let config = MIDIConfiguration(mappings: [.init(map: .xg, kind: .sfx, program: 10, target: mapped)])
    let events: [MIDIFile.Event] = [
        .init(time: 0, bytes: Array(Wire.xgOn.dropLast(2)), port: 1),
        .init(time: 0, bytes: Array(Wire.xgOn.suffix(2)), port: 1),
        .init(time: 0, bytes: [0xc0, 1, 0xf8, 0] + Wire.select(64, 0, 85), port: 1),
        .init(time: 0, bytes: [0x90, 60, 94], port: 1),
        .init(time: 0.01, bytes: Wire.select(126, 0, 1) + [0x90, 61, 115], port: 1)
    ]
    let file = try MIDIFile(events: events, duration: 0.02)
    let selected = try bank.requiredPresets(for: file, configuration: config)
    #expect(selected == [first, second, mapped, .init(bank: 6, program: 125),
                         .init(bank: 126, program: 1), .init(bank: 128, program: 0)])
    let ready = try bank.preparing(for: file, configuration: config)
    #expect(ready.presets.count == selected.count)
    let a = try MIDIRenderer(file: file, soundFont: bank, configuration: config)
    let b = try MIDIRenderer(file: file, soundFont: ready, configuration: config)
    #expect(a.ports == [1: .b])
    var expected = [Float](repeating: 0, count: 4096)
    var actual = expected
    let lhs = expected.withUnsafeMutableBufferPointer { a.render(into: $0) }
    let rhs = actual.withUnsafeMutableBufferPointer { b.render(into: $0) }
    #expect(lhs == 2048 && rhs == lhs)
    #expect(expected.contains { $0 != 0 })
    #expect(actual.elementsEqual(expected))
    #expect(throws: NeiroError.self) {
        try bank.preparing(for: file, configuration: config, maximumSampleBytes: 1)
    }
}

@Test func filePreparationFollowsMT32RunningStatusForAlternateKit() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(128, 56, "Effects")
    ]))
    let config = MIDIConfiguration(profile: .mt32)
    let effect = SoundFontAddress(bank: 128, program: 56)
    let events: [MIDIFile.Event] = [
        .init(time: 0, bytes: [0x99, 36, 90, 93]),
        .init(time: 0.01, bytes: [0xf8]),
        .init(time: 0.01, bytes: [90])
    ]
    let short = try MIDIFile(events: Array(events.prefix(2)), duration: 0.02)
    let full = try MIDIFile(events: events, duration: 0.02)
    #expect(try !bank.requiredPresets(for: short, configuration: config).contains(effect))
    #expect(try bank.requiredPresets(for: full, configuration: config).contains(effect))
    let ready = try bank.preparing(for: full, configuration: config)
    let s = try Synthesizer(soundFont: ready, configuration: config)
    #expect(s.noteTarget(key: 93, velocity: 100, channel: 9)?.preset == effect)
    #expect(s.noteTarget(key: 93, velocity: 100, channel: 9)?.key == 69)
}

@Test func filePreparationRejectsUnsupportedPortCounts() throws {
    let file = try MIDIFile(events: (0...2).map { .init(time: 0, bytes: [0xc0, 0], port: $0) }, duration: 0.1)
    let bank = try Fixture.bank()
    #expect(throws: NeiroError.self) { try bank.requiredPresets(for: file) }
}

@Test func presetScanChecksCallerStorageBeforeConsumingMessages() throws {
    try Fixture.withFile(Fixture.sf2()) { url in
        let font = try #require(neiro_bank_open(url.path, nil, 0))
        defer { neiro_bank_free(font) }
        let s = try #require(neiro_synth_create(font, 48000, 1))
        defer { neiro_synth_free(s) }
        var marks = [UInt8](repeating: 0, count: 3)
        let msg: [UInt8] = [0xc0, 1]
        #expect(neiro_synth_scan_presets(nil, 0, nil, 0, &marks, 3) == 0)
        #expect(neiro_synth_scan_presets(s, 2, msg, 2, &marks, 3) == 0)
        #expect(neiro_synth_scan_presets(s, 0, nil, 2, &marks, 3) == 0)
        #expect(neiro_synth_scan_presets(s, 0, msg, 2, nil, 3) == 0)
        #expect(neiro_synth_scan_presets(s, 0, msg, 2, &marks, 2) == 0)
        #expect(marks == [0, 0, 0])
        #expect(neiro_synth_scan_presets(s, 0, nil, 0, &marks, 3) == 1)
        #expect(marks == [1, 0, 1])
        #expect(neiro_synth_scan_presets(s, 0, msg, 2, &marks, 3) == 1)
        #expect(marks == [1, 1, 1])
    }
}

// Compare a decoded block with an independent, unprepared synth using
// short reads. Every pair crosses part and port boundaries. The channels
// have different levels, pans, filters and effect sends.
@Test func preparedFilteredVoicesKeepSlotOrderAcrossControllerAndEnvelopeChanges() throws {
    let zone = Fixture.Zone(generators: [
        (8, 8_400), (9, 84), (25, -32768), (26, -6400), (27, -32768), (28, -4800),
        (29, 660), (30, -6700), (33, -32768), (34, -6900), (35, -32768),
        (36, -4800), (37, 140), (38, -6811), (54, 1), (53, 0)
    ])
    for rate in [44_100, 96_000] {
        let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: [zone]))
        let prepared = try bank.preparing([first, second, .init(bank: 128, program: 0)])
        let ref = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 9)
        let fast = try Synthesizer(soundFont: prepared, sampleRate: rate, polyphony: 9)
        func send(_ bytes: [UInt8], _ port: MIDIPort = .a) {
            for s in [ref, fast] { s.send(bytes, port: port) }
        }
        func compare(_ frames: Int) {
            var expected = [Float]()
            while expected.count < 2 * frames {
                expected += ref.render(frames: min(11, frames - expected.count / 2))
            }
            let block = fast.render(frames: frames)
            #expect(block.elementsEqual(expected, by: { $0.bitPattern == $1.bitPattern }))
            #expect(fast.activeVoices == ref.activeVoices)
        }

        send(Wire.xgOn)
        send([0xb0, 10, 21, 91, 53, 93, 5, 74, 74])
        send([0xb1, 10, 94, 91, 13, 93, 51, 74, 56], .b)
        for key: UInt8 in [36, 38, 46, 51] {
            send([0x90, key, 102])
            send([0x91, key + 7, 93], .b)
        }
        compare(957)
        send([0x80, 38, 0, 0xe0, 39, 78])
        send([0xb1, 11, 107, 64, 127, 0x81, 53, 0], .b)
        compare(191)
        send([0x90, 56, 65, 57, 78])
        send([0xb1, 64, 0], .b)
        compare(2_065)
        #expect(fast.activeVoices > 0)
        send([0xb0, 123, 0])
        send([0xb1, 123, 0], .b)
        compare(2_048)
        #expect(fast.activeVoices == 0)
    }
}

@Test func preparedKeyReleasesStayOnTheirOwnPortAcrossMaskWordsAndReuse() throws {
    let bank = try Fixture.bank().preparing([first])
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: 131)
    for _ in 0..<65 {
        s.send([0x90, 127, 101])
        s.send([0x90, 127, 119], port: .b)
    }
    s.send([0x90, 0, 91])
    _ = s.render(frames: 27)
    #expect(s.activeVoices == 131)
    s.send([0xb0, 120, 0])
    #expect(s.activeVoices == 65)
    for _ in 0..<66 { s.send([0x90, 0, 97]) }
    _ = s.render(frames: 27)
    #expect(s.activeVoices == 131)
    for _ in 0..<65 {
        s.send([0x80, 127, 0], port: .b)
        s.send([0x90, 0, 0])
    }
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 1)
    s.send([0x80, 0, 0])
    _ = s.render(frames: 1_024)
    #expect(s.activeVoices == 0)
}

@Test func sampleBudgetCanBeQueriedWithoutPreparingOrDecoding() throws {
    for storage: SoundFont.Storage in [.mapped, .copy] {
        try Fixture.withFile(Fixture.sf2(depth: 24)) { url in
            let font = try SoundFont(url: url, storage: storage)
            #expect(try font.requiredSampleBytes(for: [first, second]) == 400)
            #expect(try font.requiredSampleBytes(for: Array(repeating: first, count: 65_536)) == 400)
            #expect(throws: NeiroError.self) { try font.requiredSampleBytes(for: []) }
            #expect(throws: NeiroError.self) { try font.requiredSampleBytes(for: [.init(bank: 3, program: 9)]) }
            #expect(throws: NeiroError.self) {
                try font.requiredSampleBytes(for: Array(repeating: first, count: 65_537))
            }
            #expect(font.preparedSampleBytes == 0 && font.decodedSampleBytes == 0)
            let n = try font.requiredSampleBytes(for: [second])
            #expect(throws: NeiroError.self) { try font.preparing([second], maximumSampleBytes: n - 1) }
            let result = try font.preparing([second], maximumSampleBytes: n)
            #expect(result.preparedSampleBytes == n)
            #expect(font.decodedSampleBytes == 0)
        }
    }
}
