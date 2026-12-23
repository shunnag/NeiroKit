// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import NeiroTestSupport
import Testing

private func makeStateSynth(_ profile: MIDIProfile = .automatic, rate: Int = 44_000) throws -> Synthesizer {
    try Synthesizer(soundFont: Wire.combined(), sampleRate: rate, polyphony: 64,
                    configuration: .init(profile: profile))
}

@Test func snapshotHeaderCapacityAndAllProfiles() throws {
    let data = TestSoundFont.data()
    let bank = try #require(data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(bank) }
    let s = try #require(neiro_synth_create(bank, 48000, 8))
    defer { neiro_synth_free(s) }
    #expect(neiro_synth_snapshot_size(nil) == 0)
    #expect(neiro_synth_snapshot(nil, nil, 0) == 0)
    #expect(neiro_synth_restore(nil, nil, 0) == 0)
    let size = neiro_synth_snapshot_size(s)
    #expect(size == 87_527)
    var buffer = [UInt8](repeating: 0xa5, count: size + 2)
    #expect(neiro_synth_snapshot(s, &buffer, size - 1) == 0)
    #expect(buffer.allSatisfy { $0 == 0xa5 })
    #expect(neiro_synth_snapshot(s, nil, size) == 0)
    #expect(neiro_synth_restore(s, nil, size) == 0)
    try buffer.withUnsafeMutableBytes { storage in
        let address = try #require(storage.baseAddress?.advanced(by: 1))
        try #require(neiro_synth_snapshot(s, address, size + 1) == size)
        #expect(neiro_synth_restore(s, address, size) == 1)
    }
    #expect(buffer.first == 0xa5 && buffer.last == 0xa5)
    #expect(Array(buffer[1...8]) == [1, 0, 0, 0, 78, 75, 83, 89])
    #expect(Array(buffer[9...12]) == (0..<4).map { UInt8(truncatingIfNeeded: size >> ($0 * 8)) })
    for profile in MIDIProfile.allCases {
        let source = try makeStateSynth(profile)
        let restored = try makeStateSynth()
        let saved = try source.snapshot()
        try restored.restore(saved)
        #expect(try restored.snapshot() == saved)
        for port in MIDIPort.allCases {
            for ch: UInt8 in 0..<16 {
                #expect(source.selection(channel: ch, port: port) == restored.selection(channel: ch, port: port))
            }
        }
    }
}

private func replaceChecksum(_ data: inout Data) {
    // Independent bit-at-a-time reference for the on-disk CRC.
    var crc = UInt32.max
    for value in data.dropFirst(16) {
        crc ^= UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 0 ? (crc >> 1) : (crc >> 1) ^ 0xedb88320 }
    }
    for i in 0..<4 { data[12 + i] = UInt8(truncatingIfNeeded: ~crc >> (8 * i)) }
}

@Test func snapshotRejectsCorruptionWithoutChangingLivePlayback() throws {
    let source = try makeStateSynth(.xg)
    source.send([0xb0, 7, 94, 91, 127, 0x90, 69, 110, 60])
    let valid = try source.snapshot()
    var verified = valid
    replaceChecksum(&verified)
    #expect(valid == verified)
    let s = try makeStateSynth(.sc88Pro), control = try makeStateSynth(.sc88Pro)
    for t in [s, control] {
        t.send([0xc0, 1, 0xb0, 91, 127, 0x90, 60, 107, 64])
        _ = t.render(frames: 2300)
    }
    let before = try s.snapshot()
    var invalid = [Data(), Data(valid.dropLast()), valid + Data([0])]
    for offset in [0, 4, 8, 12, 18, 777, valid.count - 1] {
        var damaged = valid
        damaged[offset] ^= 1
        invalid.append(damaged)
    }
    // Reject invalid fields even with a matching checksum.
    for offset in [16, 21, 333, 333 + 5, 2395, valid.count - 1] {
        var damaged = valid
        damaged[offset] = 255
        replaceChecksum(&damaged)
        invalid.append(damaged)
    }
    for bytes in invalid {
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(bytes) }
        #expect(try s.snapshot() == before)
        #expect(s.activeVoices == 1)
    }
    for t in [s, control] { t.send(113) }
    #expect(s.activeVoices == 2)
    #expect(s.render(frames: 4000) == control.render(frames: 4000))
}

@Test func snapshotIncludesRunningStatusAndPartialSysExButNoPastMessages() throws {
    let a = try makeStateSynth(.sc88Pro), b = try makeStateSynth()
    let original = try a.snapshot()
    a.send([0xf0, 0x7d] + Array(repeating: 0x5a, count: 910) + [0xf7])
    #expect(try a.snapshot() == original)
    let volume = Wire.gs([0x40, 0, 4, 0])
    a.send([0xc0, 1, 0x90, 60, 0xf8])
    a.send(Array(volume.prefix(7)), port: .b)
    let saved = try a.snapshot()
    // Data slices can start at an unaligned offset.
    try b.restore((Data([0, 1, 2]) + saved).dropFirst(3))
    #expect(b.activeVoices == 0)
    for s in [a, b] {
        s.send([110, 64, 113])
        #expect(s.activeVoices == 2)
        #expect(peak(s.render(frames: 300)) > 0)
        s.send(Array(volume.dropFirst(7)), port: .b)
        #expect(peak(s.render(frames: 512)) == 0)
    }
    #expect(try a.snapshot() == b.snapshot())

    a.send([0xf0] + Array(repeating: 34, count: 1320))
    try b.restore(a.snapshot())
    b.send([0xf7, 0xc0, 8, 3])
    #expect(b.selection()?.program == 3)
    a.send([0xf7, 0xc0])
    try b.restore(a.snapshot())
    b.send(2)
    #expect(b.selection()?.program == 2)
}

@Test func snapshotDiscardsNotesAndTailsAndPreservesHostConfiguration() throws {
    let source = try makeStateSynth(.sc88Pro)
    source.send([0xc0, 1, 0xb0, 91, 120, 93, 127, 94, 110, 0x90, 60, 100])
    _ = source.render(frames: 9100)
    let state = try source.snapshot()
    #expect(source.activeVoices == 1)
    source.releaseNotes()
    _ = source.render(frames: 1600)
    #expect(source.activeVoices == 0)
    #expect(peak(source.render(frames: 4096)) > 0)
    // Rendering voices and tails alone cannot change the musical snapshot.
    #expect(try source.snapshot() == state)

    let target = try makeStateSynth(.xg)
    target.setGain(0)
    target.send([0x90, 40, 127, 0xb0, 91, 127])
    _ = target.render(frames: 3500)
    try target.restore(state)
    #expect(target.configuration.profile == .xg)
    #expect(target.selection()?.map == .sc88Pro && target.selection()?.program == 1)
    #expect(target.activeVoices == 0)
    target.setGain(1)
    #expect(peak(target.render(frames: 20000)) == 0)
    target.setGain(0)
    try target.restore(state)
    target.send([0x90, 60, 100])
    #expect(target.activeVoices == 1 && peak(target.render(frames: 500)) == 0)
    target.reset()
    #expect(target.selection()?.map == .xg)
}

@Test func snapshotGSRetainedDirectAndPendingAddresses() throws {
    let a = try makeStateSynth(.sc88Pro)
    a.send(Wire.select(16, 1, 0) + Wire.select(1, 3, 0))
    #expect(a.selection()?.resolution == .retained)
    #expect(a.selection()?.target?.bank == 2)
    a.send([0xb0, 0, 8, 32, 3])
    try #require(a.select(bank: 8, program: 3, channel: 1))
    try #require(a.select(bank: 128, program: 25, channel: 3))
    a.send(Wire.gs([0x40, 0x13, 0x15, 1]))
    a.send(Wire.gs([0x41, 8, 60, 0]))
    let b = try makeStateSynth(.xg)
    try b.restore(a.snapshot())
    #expect(a.selection() == b.selection())
    #expect(b.selection(channel: 1)?.resolution == .direct)
    #expect(b.selection(channel: 3)?.target == .init(bank: 128, program: 25))
    #expect(try b.snapshot() == a.snapshot())
    for s in [a, b] {
        s.send([0x99, 60, 100, 0x92, 60, 100])
        #expect(s.activeVoices == 0)
        s.send([0xc0, 3])
        #expect(s.selection()?.target == .init(bank: 8, program: 3))
        s.send([0x90, 68, 107, 0x91, 64, 113, 0x93, 60, 115])
    }
    #expect(a.render(frames: 6000) == b.render(frames: 6000))
}

@Test func snapshotRestoresBothGSModulesAndParameterSelection() throws {
    let a = try makeStateSynth()
    a.send(Wire.gs([0, 0, 127, 1]))
    a.send(Wire.gs([0x40, 0, 4, 90]) + Wire.gs([0x40, 1, 0x33, 100]))
    a.send(Wire.gs([0x40, 0x11, 0x1c, 0]) + Wire.gs([0x40, 0x11, 0x16, 68]))
    a.send([0xc0, 1, 0xb0, 7, 90, 11, 99, 91, 120, 101, 0, 100, 0,
            0xe0, 125, 85, 0xd0, 80, 0xa0, 69, 55])
    a.send(Wire.gm + [0xc0, 3], port: .b)
    a.send([0xb1, 99, 1, 98, 32])
    let b = try makeStateSynth(.sc55)
    try b.restore(a.snapshot())
    #expect(b.selection()?.map == .sc88Pro)
    #expect(b.selection(port: .b)?.map == .gm)
    #expect(try a.snapshot() == b.snapshot())
    for s in [a, b] {
        s.send([6, 85, 0xb0, 6, 7, 38, 25, 0x90, 69, 125, 0x91, 64, 120])
        s.send([0x90, 55, 127], port: .b)
    }
    #expect(a.render(frames: 9400) == b.render(frames: 9400))
    b.send(Wire.gm)
    #expect(b.activeVoices == 1)
    #expect(b.selection(port: .b)?.program == 3)
}

@Test func snapshotXGSharedKitsAndEffectsRemainEditable() throws {
    let a = try makeStateSynth(.xg), b = try makeStateSynth()
    a.send(Wire.select(127, 0, 25) + Wire.select(0, 0, 0) + Wire.select(127, 0, 60))
    #expect(a.selection()?.resolution == .retained && a.selection()?.target?.program == 104)
    a.send(Wire.xg([8, 1, 7, 4]) + Wire.xg([0x32, 38, 2, 0]))
    a.send(Wire.xg([8, 2, 7, 1]))
    a.send(Wire.xg([0x31, 75, 10, 0]))
    a.send(Wire.xg([8, 3, 4, 24]) + Wire.xg([8, 3, 0x23, 40]))
    a.send(Wire.xg([8, 3, 0x6d, 75]))
    a.send(Wire.xg([0, 0, 5, 60]) + Wire.xg([2, 1, 0x24, 19]))
    a.send(Wire.xg([2, 1, 0x40, 8, 0]) + Wire.xg([2, 1, 0x5b, 3]))
    a.send(Wire.xg([2, 1, 0x42, 0, 90]) + Wire.xg([2, 1, 0x44, 0, 110]))
    a.send(Wire.xg([2, 1, 0x46, 0, 37]))
    try b.restore(a.snapshot())
    #expect(try a.snapshot() == b.snapshot())
    for s in [a, b] {
        s.send([0x91, 38, 127])
        s.send([0x99, 38, 127], port: .b)
        #expect(peak(s.render(frames: 1200)) == 0)
        s.send(Wire.xg([0x32, 38, 2, 100]))
        #expect(peak(s.render(frames: 400)) > 0)
        s.send(Wire.xg([8, 2, 7, 3]) + [0x92, 75, 127])
        #expect(s.activeVoices == 2)
        s.send([0x98, 60, 64], port: .b) // B9 only, below A4's velocity limit.
        #expect(s.activeVoices == 3)
        s.send([62, 105], port: .b) // Both B9 and the reassigned A4.
        #expect(s.activeVoices == 5)
        s.send(Wire.select(0, 0, 0) + Wire.select(127, 0, 60))
        #expect(s.selection()?.target?.program == 104)
    }
    #expect(a.render(frames: 3000) == b.render(frames: 3000))
}

@Test func snapshotRebindsRulesMissingAndExactPresets() throws {
    let original = try makeStateSynth(.gm)
    original.send([0xc0, 3, 0xc1, 2, 0xc2, 1])
    try #require(original.select(bank: 8, program: 3, channel: 3))
    let state = try original.snapshot()
    let settings = MIDIConfiguration(profile: .xg, deviceNumber: 3, mappings: [
        .init(map: .gm, kind: .melodic, program: 3, target: .init(bank: 0, program: 1)),
        .init(map: .gm, kind: .melodic, program: 1, target: nil)
    ])
    let s = try Synthesizer(soundFont: Fixture.bank(), sampleRate: 48000, polyphony: 4,
                            configuration: settings)
    try s.restore(state)
    #expect(s.configuration == settings)
    #expect(s.selection()?.resolution == .rule && s.selection()?.target?.program == 1)
    #expect(s.selection(channel: 1)?.resolution == .fallback && s.selection(channel: 1)?.target?.program == 0)
    #expect(s.selection(channel: 2)?.target == nil && s.selection(channel: 2)?.resolution == .rule)
    #expect(s.selection(channel: 3)?.target == nil && s.selection(channel: 3)?.reason == .missingPreset)
    let back = try makeStateSynth()
    try back.restore(s.snapshot())
    #expect(back.selection(channel: 3)?.target == .init(bank: 8, program: 3))
    #expect(back.selection(channel: 3)?.resolution == .direct)
    s.send([0x90, 69, 125, 0x92, 69, 127, 0x93, 69, 127])
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4800), rate: 48000) - 880) < 1)
    s.send(Wire.gsReset)
    #expect(s.selection()?.map == .gm)
    s.send(Wire.gs([0x40, 0, 0x7f, 0], id: 0x13))
    #expect(s.selection()?.map == .sc88Pro)
    s.reset()
    #expect(s.selection()?.map == .xg)
}

@Test func snapshotPreservesVariationTimingAcrossRates() throws {
    let bank = try Fixture.bank(Fixture.sf2(zones: [
        .init(generators: [(33, -32768), (34, -32768), (53, 0)])
    ]))
    let low = try Synthesizer(soundFont: bank, sampleRate: 8000)
    let high = try Synthesizer(soundFont: bank, sampleRate: 48000)
    let control = try Synthesizer(soundFont: bank, sampleRate: 48000)
    var config = Wire.xgOn + Wire.xg([2, 1, 0x40, 7, 0])
    config += Wire.xg([2, 1, 0x42, 0, 100]) + Wire.xg([2, 1, 0x46, 1, 72])
    config += Wire.xg([2, 1, 0x4c, 0, 1]) + Wire.xg([2, 1, 0x50, 0, 0])
    config += Wire.xg([2, 1, 0x5a, 1]) + [0xb0, 91, 0, 94, 127]
    low.send(config)
    control.send(config)
    let state = try low.snapshot()
    try high.restore(state)
    #expect(try control.snapshot() == state)
    for s in [high, control] { s.send([0x90, 69, 127]) }
    let block = high.render(frames: 4800)
    #expect(block == control.render(frames: 4800))
    #expect(peak(Array(block[300..<960])) == 0)
    #expect(peak(Array(block[960..<1260])) > 0)
    #expect(peak(Array(block[1920..<2220]), channel: 1) > 0)
}

@Test func snapshotMT32RoutesAndReverbAndSplitMessages() throws {
    let a = try makeStateSynth(.mt32), b = try makeStateSynth()
    a.send(Wire.mt([0x10, 0, 0, 59, 3, 3, 6]))
    a.send(Wire.mt([0x10, 0, 0x0d, 0, 16]))
    a.send(Wire.mt([0x10, 0, 0x16, 60]) + [0xe0, 0, 68])
    let reverb = Wire.mt([0x10, 0, 2, 2])
    a.send(Array(reverb.dropLast(3)))
    try b.restore(a.snapshot())
    #expect(try a.snapshot() == b.snapshot())
    for s in [a, b] {
        s.send(Array(reverb.suffix(3)))
        s.send([0x91, 60, 127, 0x92, 60, 127])
        #expect(s.activeVoices == 0)
        s.send([0x90, 69, 127])
        #expect(s.activeVoices == 1)
    }
    #expect(a.render(frames: 20000) == b.render(frames: 20000))
}

@Test func snapshotValidatesGSInsertionParametersBeforeApplyingAnything() throws {
    let synth = try makeStateSynth(.sc88Pro)
    let legacy = try synth.snapshot()
    synth.send(Wire.gs([0x40, 0x41, 0x22, 1]) + Wire.gs([0x40, 3, 0, 1, 0x56]))
    let configured = try synth.snapshot()
    try #require(configured.count > legacy.count + 37)
    let parameters = legacy.count + 6
    let restored = try makeStateSynth()
    restored.send([0x90, 69, 110])
    let original = try restored.snapshot()
    for (offset, value): (Int, UInt8) in [(0, 1), (legacy.count + 4, 0xff),
        (parameters + 2, 1), (parameters + 3, 4), (parameters + 5, 100),
        (parameters + 0x14, 0), (parameters + 0x13, 77), (parameters + 0x1f, 2)] {
        var corrupt = configured
        corrupt[offset] = value
        replaceChecksum(&corrupt)
        #expect(throws: Synthesizer.SnapshotError.self) { try restored.restore(corrupt) }
        #expect(try restored.snapshot() == original)
        #expect(restored.activeVoices == 1)
    }
    try restored.restore(configured)
    #expect(try restored.snapshot() == configured)
    try restored.restore(legacy)
    #expect(try restored.snapshot() == legacy)
}

@Test func rejectsInvalidEqualizerSectionsEvenWithValidCRC() throws {
    let s = try makeStateSynth(.xg)
    s.send(Wire.xg([2, 0x40, 9, 72]))
    let saved = try s.snapshot()
    let prefix = 87_527 + 38
    #expect(saved.count == prefix + 4 + 29)
    for i in [prefix, prefix + 4, prefix + 8, prefix + 12, prefix + 15, prefix + 32] {
        var damaged = saved
        damaged[i] = i == prefix ? 2 : (i == prefix + 4 || i == prefix + 15 ? 0 : 127)
        replaceChecksum(&damaged)
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(damaged) }
        #expect(try s.snapshot() == saved)
    }
}

@Test func snapshotPreservesLongSysExOnBothPortsAndDiscardsAnOverflow() throws {
    let a = try makeStateSynth(.xg)
    let b = try makeStateSynth()
    let initial = try a.snapshot()
    let prefix = initial.count + 38
    let first = [UInt8](repeating: 0x53, count: 1024)
    a.send([0xf0] + first)
    #expect(try a.snapshot().count == initial.count)
    a.send([UInt8](repeating: 0x2a, count: 1396 - 1024))
    a.send([0xf0] + first + first, port: .b)
    let both = try a.snapshot()
    #expect(both.count == prefix + 4 + 2048)
    #expect(both[prefix] == 2)
    #expect(both[prefix + 4] == 0x2a && both.last == 0x53)
    try b.restore(both)
    #expect(try b.snapshot() == both)
    for item in [a, b] {
        item.send(0xf7)
        item.send([0x1a, 0x2a], port: .b)
    }
    // Once in overflow no data survives, including on a v1 round trip.
    let discarded = try a.snapshot()
    #expect(discarded.count == initial.count)
    #expect(try b.snapshot() == discarded)
    try b.restore(discarded)
    b.send(first, port: .b)
    #expect(try b.snapshot() == discarded)
    b.send(0xf7, port: .b)
    #expect(try b.snapshot() == initial)

    a.send(0xf7, port: .b)
    a.send(Wire.xg([2, 0x40, 9, 72]))
    a.send([0xf0] + first + [1], port: .b)
    let equalized = try a.snapshot()
    #expect(equalized[prefix] == 3 && equalized.count == both.count + 29)
    try b.restore(equalized)
    #expect(try b.snapshot() == equalized)

    // Bad mask, high bit, nonzero padding and a v1 length with no tail.
    for (offset, byte): (Int, UInt8) in [(prefix, 0), (prefix + 4, 128), (prefix + 4 + 372, 1)] {
        var corrupt = both
        corrupt[offset] = byte
        replaceChecksum(&corrupt)
        #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(corrupt) }
    }
    var missing = initial
    missing[333..<(333 + 1031)] = both[333..<(333 + 1031)]
    replaceChecksum(&missing)
    #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(missing) }
    #expect(try b.snapshot() == equalized)
}

@Test func snapshotRejectsMalformedXGEffectsWithAValidChecksum() throws {
    let source = try makeStateSynth(.xg)
    source.send(Wire.xg([3, 0, 0, 0x4b, 0]) + Wire.xg([3, 0, 12, 3]))
    source.send(Wire.xg([3, 1, 0, 8, 0]) + Wire.xg([3, 1, 12, 31]))
    source.send(Wire.xg([2, 1, 0x40, 6, 0]) + Wire.xg([2, 1, 0x73, 65]))
    source.send(Wire.xg([2, 0x40, 1, 66]))
    source.send([0xf0, 0x7d] + Array(repeating: 1, count: 1700), port: .b)
    let valid = try source.snapshot()
    let target = try makeStateSynth(.gm)
    try target.restore(valid)
    #expect(try target.snapshot() == valid)
    target.send([0x90, 69, 120])
    let before = try target.snapshot()
    let p = valid.count - 120
    let bad: [(Int, UInt8)] = [
        (p + 2, 33), (p + 3, 128), (p + 10, 4), (p + 12, 33),
        (p + 41, 1), (p + 49, 32), (p + 54, 3), (p + 80, 7),
        (p + 82, 0), (p + 88, 1), (p + 114, 30), (p + 119, 64)
    ]
    for (position, byte) in bad {
        var damaged = valid
        damaged[position] = byte
        replaceChecksum(&damaged)
        #expect(throws: Synthesizer.SnapshotError.self) { try target.restore(damaged) }
        #expect(try target.snapshot() == before)
        #expect(target.activeVoices == 1)
    }
}

@Test func snapshotValidatesXGControllerDestinationsBeforeApplyingChanges() throws {
    let a = try makeStateSynth(.xg), b = try makeStateSynth(.gm)
    a.send(Wire.xg([8, 0, 0x1d, 71]) + Wire.xg([8, 31, 0x59, 45]))
    a.send(Wire.xg([3, 0, 12, 31]) + Wire.xg([3, 0, 16, 127]))
    let valid = try a.snapshot()
    let base = valid.count - 37 * 32
    let before = try b.snapshot()
    // The bend range stays in the v1 channel record, so AC1 and AC2
    // have offsets 23 and 30 within the controller section.
    for (i, bad): (Int, UInt8) in [(0, 39), (11, 89), (23, 96), (31 * 37 + 30, 127)] {
        var damaged = valid
        damaged[base + i] = bad
        replaceChecksum(&damaged)
        #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(damaged) }
        #expect(try b.snapshot() == before)
    }
    try b.restore(valid)
    #expect(try b.snapshot() == valid)
}

@Test func snapshotValidatesBothXGSystemBlocksEvenWithCorrectCRC() throws {
    let source = try makeStateSynth(.xg)
    source.send(Wire.xg([2, 1, 0, 2, 2]) + Wire.xg([2, 1, 32, 65, 8]))
    let saved = try source.snapshot()
    let target = try makeStateSynth(.gm)
    try target.restore(saved)
    #expect(try target.snapshot() == saved)
    target.send([0x90, 69, 120])
    let before = try target.snapshot()
    let p = saved.count - 36
    let bad: [(Int, UInt8)] = [
        (p, 65), (p + 1, 3), (p + 2, 70), (p + 3, 11), (p + 6, 61), (p + 13, 5),
        (p + 18, 2), (p + 19, 5), (p + 20, 128), (p + 22, 0), (p + 34, 2)
    ]
    for (position, byte) in bad {
        var copy = saved
        copy[position] = byte
        replaceChecksum(&copy)
        #expect(throws: Synthesizer.SnapshotError.self) { try target.restore(copy) }
        #expect(try target.snapshot() == before)
        #expect(target.activeVoices == 1)
    }
}

@Test func snapshotUsesTheLegacySystemEffectFieldsWhenNoExtensionIsPresent() throws {
    let old = try makeStateSynth(.xg)
    var data = try old.snapshot()
    #expect(data[0] == 1)
    // Header, flags/serial, first module up to EffectSettings.
    let start = 16 + 5 + 1 + 4 * 4 + 1 + 3
    func set(_ index: Int, _ value: Float) {
        let pos = start + index * 4
        data.replaceSubrange(pos..<(pos + 4), with: (0..<4).map {
            UInt8(truncatingIfNeeded: value.bitPattern >> ($0 * 8))
        })
    }
    set(2, 0.75 + 0.5 * 32 / 127)
    set(6, 50 * 0.06)
    set(7, 60 * 0.0001)
    set(9, -30 * 0.9 / 63)
    // Twenty Float32 fields followed by the delay flag.
    data[start + 81] = 2
    data[start + 82] = 66
    replaceChecksum(&data)
    try old.restore(data)
    let expected = try makeStateSynth(.xg)
    expected.send(Wire.xg([2, 1, 0, 2, 0]) + Wire.xg([2, 1, 2, 32]))
    expected.send(Wire.xg([2, 1, 32, 66, 0]) + Wire.xg([2, 1, 34, 50]))
    expected.send(Wire.xg([2, 1, 35, 60]) + Wire.xg([2, 1, 36, 34]))
    #expect(try old.snapshot().elementsEqual(expected.snapshot()))
    for s in [old, expected] { s.send([0xb0, 91, 127, 93, 127, 0x90, 69, 120]) }
    #expect(old.render(frames: 8000).elementsEqual(expected.render(frames: 8000)))
}

@Test func snapshotValidatesXGDrumNoteOffEditsAndKeepsLegacyDefaultsSmall() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    #expect(base.count == 87_527)
    // Whistles take Note Off by default and need no extension.
    s.send(Wire.xg([0x30, 71, 9, 1]))
    #expect(try s.snapshot().count == base.count)
    s.send(Wire.xg([0x30, 38, 9, 1]) + Wire.xg([0x33, 83, 9, 1]))
    let state = try s.snapshot()
    let start = base.count + 38 + 4
    try #require(state.count == start + 64)
    #expect(state[start - 4] == 32)
    #expect(state[start + 4] == 64)
    #expect(state[start + 48 + 10] == 8)
    let dest = try makeStateSynth()
    try dest.restore(state)
    #expect(try dest.snapshot() == state)
    dest.send([0x90, 65, 117])
    let before = try dest.snapshot()
    // No implicit keys outside the mapped range, no redundant section,
    // and no contradiction between the base switch and the extension.
    for i in 0..<4 {
        var bad = state
        switch i {
        case 0: bad[start] = 1
        case 1: bad[start + 3] |= 1 << 5
        case 2: bad.replaceSubrange(start..., with: repeatElement(UInt8(0), count: 64))
        default: bad[13_403 + 11 + 38 * 16 + 14] = 0
        }
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try dest.restore(bad) }
        #expect(try dest.snapshot() == before)
        #expect(dest.activeVoices == 1)
    }
    s.send(Wire.xg([0, 0, 0x7d, 0]) + Wire.xg([0, 0, 0x7d, 3]))
    #expect(try s.snapshot().count == base.count)
}

@Test func snapshotValidatesGSControllerRowsAndPreservesLegacySize() throws {
    let s = try makeStateSynth(.sc88Pro)
    let original = try s.snapshot()
    s.send(Wire.gs([0x40, 0x21, 0x10, 76]))
    // The range remains in the existing RPN 0 field.
    #expect(try s.snapshot().count == original.count)
    s.send(Wire.gs([0x40, 0x11, 0x1f, 8]))
    s.send(Wire.gs([0x40, 0x21, 0x20, 52]))
    s.send(Wire.gs([0x50, 0x2f, 0x5a, 127]))
    let saved = try s.snapshot()
    let first = saved.count - 32 * 67
    #expect(first == original.count + 38 + 4)
    #expect(saved[first - 4] == 64)
    #expect(saved[first] == 8)
    #expect(saved[first + 23] == 52)
    #expect(saved.last == 127)
    let copy = try makeStateSynth(.xg)
    let before = try copy.snapshot()
    for (i, bad): (Int, UInt8) in [(0, 96), (1, 127), (2, 39), (23, 89), (67 * 31 + 66, 128)] {
        var invalid = saved
        invalid[first + i] = bad
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == before)
    }
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    copy.send(Wire.gs([0x40, 0x11, 0x1f, 16]))
    copy.send(Wire.gs([0x40, 0x21, 0x20, 64]))
    copy.send(Wire.gs([0x50, 0x2f, 0x5a, 0]))
    copy.send(Wire.gs([0x40, 0x21, 0x10, 66]))
    #expect(try copy.snapshot() == original)
}

@Test func snapshotValidatesGSControllerProfilesIndependentlyInDualMode() throws {
    let s = try makeStateSynth(.sc88Pro)
    s.send(Wire.gs([0, 0, 0x7f, 1]))
    s.send(Wire.gm, port: .a)
    s.send(Wire.gs([0x40, 0x21, 0x50, 52]), port: .b)
    let saved = try s.snapshot()
    let copy = try makeStateSynth()
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    // A valid numerical depth on the GM side is still invalid here.
    var invalid = saved
    invalid[saved.count - 32 * 67 + 2] = 76
    replaceChecksum(&invalid)
    #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
    #expect(try copy.snapshot() == saved)
}

@Test func snapshotValidatesXGPitchEGAndRestoresAllParts() throws {
    let synth = try makeStateSynth(.xg)
    let clean = try synth.snapshot()
    synth.send(Wire.xg([8, 0, 0x69, 0]) + Wire.xg([8, 31, 0x6c, 127]))
    let saved = try synth.snapshot()
    let start = clean.count + 38 + 4
    try #require(saved.count == start + 128)
    #expect(saved[start - 4] == 128)
    #expect(saved[start] == 0 && saved[start + 127] == 127)
    let copy = try makeStateSynth(.gm)
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    copy.send([0x90, 69, 100])
    let before = try copy.snapshot()
    for i in 0...4 {
        var bad = saved
        if i == 4 { bad.replaceSubrange(start..., with: repeatElement(UInt8(64), count: 128)) }
        else { bad[start + (4 * 31) + i] = 128 }
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(bad) }
        #expect(try copy.snapshot() == before)
        #expect(copy.activeVoices > 0)
    }
    synth.send(Wire.xg([8, 0, 0x69, 64]) + Wire.xg([8, 31, 0x6c, 64]))
    #expect(try synth.snapshot() == clean)
    copy.send(Wire.xgOn)
    #expect(try copy.snapshot() == clean)
}

@Test func snapshotAcceptsOnlyReachableXGVoiceEQAndDrumEQFields() throws {
    let s = try makeStateSynth(.xg)
    let clean = try s.snapshot()
    s.send(Wire.xg([8, 31, 0x76, 40]))
    let part = try s.snapshot()
    let start = clean.count + 38 + 4
    try #require(part.count == start + 32 * 5)
    #expect(part[start - 3] == 1)
    #expect(part[start + 31 * 5 + 2] == 40)
    s.send(Wire.xg([0x33, 91, 0x50, 0]))
    let both = try s.snapshot()
    try #require(both.count == part.count + 4 * 79 * 5)
    #expect(both[start - 3] == 3 && both.last == 0)
    let copy = try makeStateSynth(.xg, rate: 96_000)
    try copy.restore(both)
    #expect(try copy.snapshot() == both)
    copy.send([0x90, 69, 110])
    let before = try copy.snapshot()
    for (i, byte): (Int, UInt8) in [(start, 129), (start + 2, 3), (start + 3, 59),
                                   (start + 31 * 5 + 2, 12), (part.count + 3, 27),
                                   (both.count - 3, 41), (both.count - 1, 64)] {
        var invalid = both
        invalid[i] = byte
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == before)
        #expect(copy.activeVoices > 0)
    }
    s.send(Wire.xg([0, 0, 0x7d, 3]))
    #expect(try s.snapshot() == part)
    s.send(Wire.xg([8, 31, 0x76, 12]))
    #expect(try s.snapshot() == clean)
}

@Test func snapshotValidatesVLControlsSentBeforeTheFirstProgramChange() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    s.send(Wire.xg([8, 0, 0x70, 52]) + Wire.xg([8, 31, 0x71, 127]))
    let saved = try s.snapshot()
    let p = base.count + 38 + 4
    try #require(saved.count == p + 64)
    #expect(saved[p - 3] == 4 && saved[p] == 52 && saved.last == 127)
    let copy = try makeStateSynth(.gm)
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    for (i, bad): (Int, UInt8) in [(0, 39), (62, 89), (63, 128)] {
        var invalid = saved
        invalid[p + i] = bad
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == saved)
    }
    copy.send(Wire.xgOn)
    #expect(try copy.snapshot() == base)
}

@Test func snapshotValidatesDrumVelocityIndependentlyFromPartEQAndVL() throws {
    let s = try makeStateSynth(.xg)
    s.send(Wire.xg([8, 0, 0x71, 31]) + Wire.xg([8, 31, 0x73, 100]))
    let base = try s.snapshot()
    s.send(Wire.xg([0x30, 13, 0x60, 48]) + Wire.xg([0x33, 91, 0x61, 80]))
    let saved = try s.snapshot()
    try #require(saved.count == base.count + 4 * 79 * 2)
    #expect(saved[base.count] == 240 && saved.last == 16)
    let copy = try makeStateSynth(.xg)
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    for (offset, value): (Int, UInt8) in [(0, 17), (1, 239), (4 * 79 * 2 - 1, 127)] {
        var invalid = saved
        invalid[base.count + offset] = value
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == saved)
    }
    copy.send(Wire.xg([0x30, 13, 0x60, 64]) + Wire.xg([0, 0, 0x7d, 3]))
    #expect(try copy.snapshot() == base)
}

@Test func snapshotValidatesVoiceReserveEvenWithCorrectCRC() throws {
    let xg = try makeStateSynth(.xg), gs = try makeStateSynth(.sc55)
    let copy = try makeStateSynth()
    let original = try copy.snapshot()
    xg.send(Wire.xg([8, 0, 0, 6]))
    gs.send(Wire.gs([0x40, 1, 0x10, 0, 24] + Array(repeating: 0, count: 14)))
    for synth in [xg, gs] {
        let saved = try synth.snapshot()
        try #require(saved.count == original.count + 38 + 4 + 32)
        #expect(saved[saved.count - 35] == 16)
        try copy.restore(saved)
        #expect(try copy.snapshot() == saved)
        copy.send([0x90, 69, 95])
        let playing = try copy.snapshot()
        for (offset, value): (Int, UInt8) in [(0, 65), (9, 5), (31, 3)] {
            var invalid = saved
            invalid[invalid.count - 32 + offset] = value
            replaceChecksum(&invalid)
            #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
            #expect(try copy.snapshot() == playing)
            #expect(copy.activeVoices == 1)
        }
    }
    try copy.restore(original)
    #expect(try copy.snapshot() == original)
}

@Test func snapshotGSReturnsValidateBothModulesBeforeRestoring() throws {
    for dual in [false, true] {
        let source = try makeStateSynth(.sc88Pro)
        if dual {
            source.send(Wire.gs([0, 0, 127, 1]))
            source.send(Wire.gs([0x50, 1, 0x39, 4]))
        }
        let original = try source.snapshot()
        source.send(Wire.gs([0x40, 1, 0x32, 6]))
        let valid = try source.snapshot()
        if !dual { #expect(valid.count == original.count + 38 + 4 + 16) }
        let target = try makeStateSynth(.gm)
        try target.restore(valid)
        #expect(try target.snapshot() == valid)
        target.send([0x90, 69, 110])
        let before = try target.snapshot()
        var corrupt: [(Int, UInt8)] = [(0, 8), (1, 128), (2, 128), (3, 128), (4, 8), (5, 8), (6, 8),
                                       (7, 1), (8, 8), (11, 3), (14, 1), (15, 1)]
        if dual { corrupt += [(3, 1), (6, 2)] }
        else { corrupt += [(8, 5), (13, 2)] }
        for (index, value) in corrupt {
            var damaged = valid
            damaged[damaged.count - 16 + index] = value
            replaceChecksum(&damaged)
            #expect(throws: Synthesizer.SnapshotError.self) { try target.restore(damaged) }
            #expect(try target.snapshot() == before)
            #expect(target.activeVoices == 1)
        }
    }
}

@Test func xgReferenceSnapshotRejectsRedundantAndForeignTuning() throws {
    let s = try makeStateSynth(.xg)
    let plain = try s.snapshot()
    s.send([0xf0, 0x43, 0x10, 0x27, 0x30, 0, 0, 12, 0, 0, 0xf7])
    let saved = try s.snapshot()
    #expect(saved.count == plain.count + 38 + 4 + 1)
    #expect(saved.last == 192)
    for (offset, replacement): (Int, UInt8) in [(saved.count - 1, 128), (16, 1), (21, 0)] {
        var broken = saved
        broken[offset] = replacement
        replaceChecksum(&broken)
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(broken) }
        #expect(try s.snapshot() == saved)
    }
    try s.restore(plain)
    s.send(Wire.xgOn)
    #expect(try s.snapshot() == plain)
}

@Test func snapshotPreservesVLControlSourcesAndExplicitZeroes() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    s.send(Wire.xg([9, 0, 3, 2]) + Wire.xg([9, 0, 4, 127]))
    s.send(Wire.xg([9, 15, 21, 98]) + Wire.xg([9, 15, 22, 0]))
    s.send([0xb0, 2, 0, 4, 127, 13, 0])
    let data = try s.snapshot()
    let p = base.count + 38 + 4
    try #require(data.count == p + 16 * 21)
    #expect(data[p - 3] == 128)
    #expect(data[p] == 2 && data[p + 1] == 127 && data[p + 20] == 5)
    #expect(data[data.count - 3] == 98 && data[data.count - 2] == 0)
    let copy = try makeStateSynth(.gm)
    try copy.restore(data)
    #expect(try copy.snapshot() == data)
    for (i, value): (Int, UInt8) in [(0, 99), (1, 128), (20, 8), (20, 7), (333, 99)] {
        var invalid = data
        invalid[p + i] = value
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == data)
    }
    copy.send(Wire.xgOn)
    #expect(try copy.snapshot() == base)
}

@Test func muSnapshotChecksUtilityFieldsAndRejectsIncompatibleProfiles() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    s.send([0xf0, 0x43, 0x10, 0x49, 0, 0, 0x12, 0, 0xf7])
    let saved = try s.snapshot()
    let start = base.count + 38 + 4
    try #require(saved.count == start + 4)
    #expect(saved[start - 2] == 1 && Array(saved.suffix(4)) == [0, 0, 1, 1])
    let copy = try makeStateSynth()
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    for (offset, replacement): (Int, UInt8) in [
        (start, 3), (start, 2), (start + 1, 2), (start + 2, 2), (start + 3, 2), (16, 1), (21, 0)
    ] {
        var bad = saved
        bad[offset] = replacement
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(bad) }
        #expect(try copy.snapshot() == saved)
    }
    try copy.restore(base)
    #expect(try copy.snapshot() == base)
}

@Test func vlInternalSnapshotRejectsInvalidPointersAndInactiveReceiver() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    s.send(vlSlotMessage(0, 2, 4))
    let saved = try s.snapshot()
    let start = base.count + 38 + 4
    try #require(saved.count == start + 128)
    #expect(saved[start - 2] == 2 && saved[start] == 3 && saved[start + 1] == 4)
    for (offset, replacement): (Int, UInt8) in [
        (start, 4), (start, 0), (start + 1, 128), (start + 127, 1), (16, 1), (21, 0)
    ] {
        var bad = saved
        bad[offset] = replacement
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(bad) }
        #expect(try s.snapshot() == saved)
    }
    try s.restore(base)
    #expect(try s.snapshot() == base)
}

@Test func vlNativeSnapshotChecksTheCompleteSystemAndPreservesOtherControls() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    for (address, value): (UInt8, UInt8) in [(11, 1), (16, 2), (23, 127)] {
        s.send([0xf0, 0x43, 0x10, 0x57, 0, 0, address, value, 0xf7])
    }
    let saved = try s.snapshot()
    let start = base.count + 38 + 4
    try #require(saved.count == start + 13)
    #expect(saved[start - 2] == 4)
    #expect(Array(saved.suffix(13)) == [1, 64, 0, 0, 0, 2, 48, 80, 42, 27, 80, 37, 127])
    let copy = try makeStateSynth()
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    for (offset, replacement): (Int, UInt8) in [
        (start, 2), (start + 1, 47), (start + 1, 81), (start + 2, 2),
        (start + 3, 2), (start + 4, 2), (start + 5, 3), (start + 12, 128), (16, 1), (21, 0)
    ] {
        var bad = saved
        bad[offset] = replacement
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(bad) }
        #expect(try copy.snapshot() == saved)
    }
    s.send(vlSlotMessage(3, 1, 25) + Wire.xg([9, 15, 3, 2]) + Wire.xg([9, 15, 4, 127]))
    let all = try s.snapshot()
    try copy.restore(all)
    #expect(try copy.snapshot() == all)
    try copy.restore(base)
    #expect(try copy.snapshot() == base)
}

@Test func snapshotChecksSGSelectionAndPlayingAddressWithValidChecksum() throws {
    let s = try makeStateSynth(.xg)
    s.send(Wire.select(82, 0, 20))
    let saved = try s.snapshot()
    let selected = 2395 + 256 + 4 + 2
    let playing = selected + 7 + 1
    let lite = UInt8(NEIRO_XG_LITE.rawValue)
    for start in [selected, playing] {
        try #require(saved[start + 1] == UInt8(NEIRO_SG.rawValue))
        for (offset, bad): (Int, UInt8) in [(0, lite), (1, 6), (2, 64), (3, 1)] {
            var invalid = saved
            invalid[start + offset] = bad
            replaceChecksum(&invalid)
            #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(invalid) }
            #expect(try s.snapshot() == saved)
        }
    }
}

@Test func gsUserToneSnapshotChecksEveryFieldAndRejectsAnEmptyBlock() throws {
    let s = try makeStateSynth(.sc88Pro)
    let clean = try s.snapshot()
    s.send(Wire.gs([0x20, 0x1a, 127, 127]))
    let saved = try s.snapshot()
    let start = clean.count + 38 + 4
    try #require(saved.count == start + 256 * 11)
    let delay = start + 255 * 11 + 3 + 2
    #expect(saved[delay] == 63)
    for (offset, wrong): (Int, UInt8) in [
        (start, 4), (start + 1, 129), (start + 2, 129), (start + 3, 64), (delay, 191), (delay, 0)
    ] {
        var bad = saved
        bad[offset] = wrong
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(bad) }
        #expect(try s.snapshot() == saved)
    }
    s.send(Wire.gs([0x20, 0x1a, 127, 64]))
    #expect(try s.snapshot() == clean)
}

@Test func gsUserKitSnapshotChecksNamesKeysAndLiveWorkingCopies() throws {
    let s = try makeStateSynth(.sc88Pro)
    let clean = try s.snapshot()
    s.send(Wire.gs([0x21, 0, 0] + Array("Recorded Kit".utf8)))
    s.send(Wire.gs([0x21, 0x1a, 127, 1]))
    s.send(Wire.gs([0x21, 0x1b, 127, 25]))
    s.send(Wire.gs([0x21, 0x1c, 127, 69]))
    s.send(Wire.select(0, 3, 65, channel: 9))
    s.send(Wire.gs([0x41, 2, 127, 53]))
    let start = clean.count + 38 + 4
    let original = try s.snapshot()
    try #require(original.count == start + 24 + 256 * 12)
    let last = start + 24 + 255 * 12
    let copy = try makeStateSynth(.xg)
    try copy.restore(original)
    #expect(try copy.snapshot() == original)
    #expect(copy.noteTarget(key: 127, velocity: 90, channel: 9)?.key == 69)
    for (offset, value): (Int, UInt8) in [
        (start, 31), (start + 23, 128), (last, 129), (last + 6, 3), (last + 7, 2),
        (last + 9, 0), (last + 9, 4), (last + 10, 129), (last + 11, 129)
    ] {
        var bad = original
        bad[offset] = value
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(bad) }
        #expect(try copy.snapshot() == original)
    }
    try copy.restore(clean)
    #expect(try copy.snapshot() == clean)
}

@Test func gsUserEffectSnapshotValidatesSourcesAndTypedParameters() throws {
    let s = try makeStateSynth(.sc88Pro)
    let clean = try s.snapshot()
    s.send(Wire.gs([0x22, 0, 63, 1, 0]))
    s.send(Wire.gs([0x22, 9, 63, 76]))
    let saved = try s.snapshot()
    let start = clean.count + 38 + 4
    try #require(saved.count == start + 64 * 22)
    let eq = start + 63 * 22
    for (offset, value): (Int, UInt8) in [
        (start, 1), (eq, 128), (eq, 0x40), (eq + 1, 127), (eq + 2, 2),
        (eq + 8, 51), (eq + 8, 77), (eq + 21, 129)
    ] {
        var bad = saved
        bad[offset] = value
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try s.restore(bad) }
        #expect(try s.snapshot() == saved)
    }
    try s.restore(clean)
    #expect(try s.snapshot() == clean)
}

@Test func vlBoardSnapshotValidatesAllSerialsBeforeRestoring() throws {
    let s = try makeStateSynth(.xg)
    let base = try s.snapshot()
    s.send(Wire.xg([0x70, 0, 0, 0]) + Wire.xg([0x70, 0, 7, 15]))
    let data = try s.snapshot()
    let start = base.count + 38 + 4
    try #require(data.count == start + 8)
    #expect(data[start - 2] == 64)
    #expect(Array(data.suffix(8)) == [0, 127, 127, 127, 127, 127, 127, 15])
    let copy = try makeStateSynth(.gm)
    try copy.restore(data)
    #expect(try copy.snapshot() == data)
    for (index, value): (Int, UInt8) in [
        (start, 16), (start + 1, 126), (start + 2, 128), (start + 7, 255), (16, 1), (21, 0)
    ] {
        var invalid = data
        invalid[index] = value
        replaceChecksum(&invalid)
        #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(invalid) }
        #expect(try copy.snapshot() == data)
    }
    var empty = data
    for i in 0..<8 { empty[start + i] = 127 }
    replaceChecksum(&empty)
    #expect(throws: Synthesizer.SnapshotError.self) { try copy.restore(empty) }
    #expect(try copy.snapshot() == data)
    try copy.restore(base)
    #expect(try copy.snapshot() == base)
}

@Test func snapshotValidatesSeparateVLScaleAndPitch() throws {
    let a = try makeStateSynth(.xg), b = try makeStateSynth(.gm)
    let before = try a.snapshot()
    a.send([0xf0, 0x43, 0x10, 0x57, 8, 0, 0x41, 71, 0xf7])
    a.send([0xf0, 0x43, 0x10, 0x57, 8, 0, 0x6c, 17, 0xf7])
    let saved = try a.snapshot()
    let start = before.count + 38 + 4
    try #require(saved.count == start + 16 * 16)
    #expect(saved[start - 2] == 0x80)
    #expect(saved[start] == 7 && saved[start + 255] == 17)
    try b.restore(saved)
    #expect(try b.snapshot() == saved)
    b.send([0x90, 69, 100])
    let playing = try b.snapshot()
    for offset in [0, 11, 12, 15, 255, 256] {
        var bad = saved
        if offset == 256 {
            for part in 0..<16 {
                bad[start + 16 * part] = 0
                bad[start + 16 * part + 15] = 64
            }
        } else {
            bad[start + offset] = 128
        }
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(bad) }
        #expect(try b.snapshot() == playing)
        #expect(b.activeVoices > 0)
    }
    a.send([0xf0, 0x43, 0x10, 0x57, 8, 0, 0x41, 64, 0xf7])
    a.send([0xf0, 0x43, 0x10, 0x57, 8, 0, 0x6c, 64, 0xf7])
    #expect(try a.snapshot() == before)
}

@Test func snapshotKeepsVLKeyboardScalingSeparateFromScaleTuning() throws {
    let a = try makeStateSynth(.xg), b = try makeStateSynth(.gm)
    let before = try a.snapshot()
    let header: [UInt8] = [0xf0, 0x43, 0x10, 0x57, 9, 0, 0x17]
    let values: [UInt8] = [0, 127, 121, 8]
    let defaults: [UInt8] = [60, 64, 60, 64]
    a.send(header + values + [0xf7])
    let saved = try a.snapshot()
    let start = before.count + 38 + 4
    try #require(saved.count == start + 4)
    #expect(saved[start - 1] == 1)
    #expect(Array(saved.suffix(4)) == values)
    try b.restore(saved)
    #expect(try b.snapshot() == saved)
    b.send([0x90, 69, 100])
    let playing = try b.snapshot()
    for i in 0...4 {
        var bad = saved
        if i < 4 { bad[start + i] = 128 }
        else { bad.replaceSubrange(start..<start + 4, with: defaults) }
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(bad) }
        #expect(try b.snapshot() == playing)
        #expect(b.activeVoices > 0)
    }
    a.send(header + defaults + [0xf7])
    #expect(try a.snapshot() == before)
    try b.restore(before)
    #expect(try b.snapshot() == before)
}

@Test func snapshotSGAndVLAssignmentsUseSeparateSlotsAndRejectInvalidPartNumbers() throws {
    let a = try makeStateSynth(.xg), b = try makeStateSynth(.gm)
    let base = try a.snapshot()
    a.send(Wire.xg([0x70, 0, 0, 1]) + Wire.xg([0x70, 1, 0, 12]) + Wire.xg([0x70, 1, 7, 15]))
    let saved = try a.snapshot()
    let start = base.count + 38 + 4
    try #require(saved.count == start + 16)
    #expect(saved[start - 1] == 2)
    #expect(saved[start] == 1)
    #expect(Array(saved.suffix(8)) == [12, 127, 127, 127, 127, 127, 127, 15])
    try b.restore(saved)
    #expect(try b.snapshot() == saved)
    b.send([0x90, 69, 96])
    let playing = try b.snapshot()
    for (i, v): (Int, UInt8) in [(start + 8, 16), (start + 9, 126), (start + 15, 128), (21, 0)] {
        var bad = saved
        bad[i] = v
        replaceChecksum(&bad)
        #expect(throws: Synthesizer.SnapshotError.self) { try b.restore(bad) }
        #expect(try b.snapshot() == playing)
        #expect(b.activeVoices > 0)
    }
}
