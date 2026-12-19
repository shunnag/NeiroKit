// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func userRow(_ field: UInt8, _ value: UInt8, slot: UInt8 = 9, bank: UInt8 = 64) -> [UInt8] {
    Wire.gs([0x20, (bank - 64) << 4 | field, slot, value])
}

private func userTone(_ map: UInt8 = 3, _ variation: UInt8 = 0, _ pc: UInt8 = 1,
                      slot: UInt8 = 9, bank: UInt8 = 64) -> [UInt8] {
    userRow(0, map, slot: slot, bank: bank) + userRow(1, variation, slot: slot, bank: bank) +
        userRow(2, pc, slot: slot, bank: bank)
}

private let userPC = Wire.select(64, 3, 9)
private let octave = SoundFontAddress(bank: 0, program: 1)
private let concert = SoundFontAddress(bank: 0, program: 0)

@Test func gsUserToneUsesItsOwnMapAndSharesBothBanksAcrossPorts() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88Pro))
    s.send(Wire.gs([0, 0, 0x7f, 1]))
    s.send(userTone(1, 16, 0, slot: 0), port: .b)
    s.send(userTone(2, 8, 3, slot: 127, bank: 65), port: .a)
    s.send(userTone(3, 8, 3, slot: 127), port: .b)
    for port: MIDIPort in [.a, .b] {
        for map: UInt8 in [2, 3] {
            s.send(Wire.select(64, map, 0), port: port)
            #expect(s.selection(port: port)?.target == SoundFontAddress(bank: 2, program: 0))
            s.send(Wire.select(65, map, 127), port: port)
            #expect(s.selection(port: port)?.target == SoundFontAddress(bank: 8, program: 0))
            s.send(Wire.select(64, map, 127), port: port)
            #expect(s.selection(port: port)?.target == SoundFontAddress(bank: 8, program: 3))
            #expect(s.selection(port: port)?.resolution == .alias)
            #expect(s.selection(port: port)?.msb == 64 && s.selection(port: port)?.program == 127)
        }
        s.send(Wire.select(64, 1, 0), port: port)
        #expect(s.selection(port: port)?.resolution == .retained)
        #expect(s.selection(port: port)?.target == SoundFontAddress(bank: 8, program: 3))
    }
}

@Test func gsUserToneHandlesAllProgramsAndSplitIndividualMessages() throws {
    let s = try Synthesizer(soundFont: Fixture.bank(), configuration: .init(profile: .sc88))
    for i: UInt8 in 0...127 {
        let map = userRow(0, 2, slot: i)
        s.send(Array(map.prefix(7)))
        s.send([0xf8])
        s.send(Array(map.dropFirst(7)) + userRow(2, i % 2, slot: i))
    }
    s.send(Wire.select(64, 0, 9))
    #expect(s.selection()?.resolution == .retained)
    let partial = try s.snapshot()
    s.reset()
    try s.restore(partial)
    for i: UInt8 in 0...127 {
        s.send(userRow(1, 0, slot: i))
        s.send(Wire.select(64, 0, i))
        #expect(s.selection()?.target == (i % 2 == 0 ? concert : octave))
        #expect(s.selection()?.resolution == .alias)
    }
}

@Test func gsUserToneRejectsMalformedOrUnaddressedWritesAtomically() throws {
    let bank = try Fixture.bank()
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .sc88))
    s.send(userTone() + userPC)
    s.send([0xf6]) // End running status before comparing snapshots across SysEx.
    let original = try s.snapshot()
    var checksum = userRow(2, 0)
    checksum[checksum.count - 2] ^= 1
    for bad in [checksum, Wire.gs([0x20, 2, 9, 0, 1]), Wire.gs([0x20, 0, 9, 1, 4]), Wire.gs([0x20, 0, 0, 0]),
                Wire.gs([0x20, 1, 127, 1, 2]), Wire.gs([0x20, 0x0b, 9, 5]),
                Wire.gs([0x20, 0x20, 9, 1]), Wire.gs([0x20, 2, 9, 0], id: 0x11)] {
        s.send(bad)
        #expect(try s.snapshot() == original)
    }
    for profile: MIDIProfile in [.sc55, .gm, .xg, .xgLite, .xgLiteExtended, .mt32] {
        let other = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        let before = try other.snapshot()
        other.send(userTone())
        #expect(try other.snapshot() == before)
    }
}

@Test func gsUserToneIsLocalToTheSynthAndSurvivesGSInitialization() throws {
    let bank = try Fixture.bank(), config = MIDIConfiguration(profile: .sc88Pro)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    let other = try Synthesizer(soundFont: bank, configuration: config)
    s.send(userTone() + Wire.gsReset + userPC)
    #expect(s.selection()?.target == octave)
    other.send(userPC)
    #expect(other.selection()?.resolution == .retained)
    #expect(other.selection()?.target == concert)
    s.send(Wire.gm + Wire.gsReset + userPC)
    #expect(s.selection()?.target == octave)
    s.reset()
    s.send(userPC)
    #expect(s.selection()?.resolution == .retained)
    #expect(s.selection()?.target == concert)
}

@Test func gsUserToneFollowsExplicitRulesWithoutRecursiveLookups() throws {
    let target = SoundFontAddress(bank: 0, program: 3)
    let config = MIDIConfiguration(profile: .sc88Pro, mappings: [
        .init(map: .sc88, program: 1, target: target),
        .init(map: .sc88Pro, variation: 65, program: 9, target: octave)
    ])
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: config)
    s.send(userTone(2) + userPC)
    #expect(s.selection()?.target == target)
    #expect(s.selection()?.resolution == .rule)
    s.send(userTone(2, 0, 0, bank: 65) + Wire.select(65, 3, 9))
    #expect(s.selection()?.target == octave)
    #expect(s.selection()?.resolution == .rule)
    s.send(userTone(3, 64, 9) + userPC)
    #expect(s.selection()?.resolution == .silent)
    #expect(s.selection()?.target == nil)
    #expect(s.noteTarget(key: 69, velocity: 110) == nil)
    s.send(userTone(3) + userPC)
    #expect(s.selection()?.target == octave)
}

@Test func gsUserTonePreservesIgnoredAndPendingRequestsWhileRebinding() throws {
    let bank = try Fixture.bank(), config = MIDIConfiguration(profile: .sc88Pro)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    s.send(userTone() + userPC + Wire.select(7, 3, 0))
    #expect(s.selection()?.resolution == .retained)
    #expect(s.selection()?.target == octave)
    s.send([0xb0, 0, 0])
    s.send(userRow(2, 0), port: .b)
    #expect(s.selection()?.msb == 7 && s.selection()?.resolution == .retained)
    #expect(s.selection()?.target == concert)
    let saved = try s.snapshot()
    let copy = try Synthesizer(soundFont: bank, configuration: config)
    try copy.restore(saved)
    #expect(try copy.snapshot() == saved)
    s.send(userRow(2, 1))
    #expect(s.selection()?.target == octave)
    #expect(copy.selection()?.target == concert)
    copy.send([0xc0, 1])
    #expect(copy.selection()?.msb == 0 && copy.selection()?.resolution == .exact)
    #expect(copy.selection()?.target == octave)
}

private func partMod(_ field: UInt8, _ value: Int) -> [UInt8] {
    Wire.gs([0x40, 0x11, 0x30 + field, UInt8(64 + value)])
}

@Test func gsUserToneCombinesEightEditsWithPartAndLiveNRPN() throws {
    let bank = try Fixture.bank(Fixture.sf2(zones: [.init(generators: [
        (6, 30), (8, 9_500), (9, 20), (23, -8_000), (24, 50), (33, -32_768),
        (34, -8_200), (35, -32_768), (36, -6_000), (37, 55), (38, -7_200), (54, 1), (53, 0)
    ])]))
    let config = MIDIConfiguration(profile: .sc88Pro)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    let ref = try Synthesizer(soundFont: bank, configuration: config)
    let offsets = [-5, 7, -4, 3, 6, -3, 4, 8]
    let part = [20, 4, -9, 8, -5, 6, -2, -7]
    s.send(userTone())
    for i in 0..<8 {
        s.send(userRow(UInt8(i + 3), UInt8(64 + offsets[i])) + partMod(UInt8(i), part[i]))
        ref.send(partMod(UInt8(i), part[i] + offsets[i]))
    }
    s.send(userPC)
    ref.send(Wire.select(0, 3, 1))
    for changes: [UInt8] in [[0x90, 69, 115], [0xb0, 1, 43], [0xe0, 72, 69], [0x80, 69, 0]] {
        s.send(changes)
        ref.send(changes)
        if changes[0] == 0xe0 {
            s.send([0xb0, 99, 1, 98, 32, 6, 59])
            ref.send([0xb0, 99, 1, 98, 32, 6, 55])
        }
        let expected = ref.render(frames: 1_717)
        if changes[0] == 0x90 { #expect(expected.contains { $0 != 0 }) }
        #expect(s.render(frames: 1_717) == expected)
    }
}

@Test func gsUserToneEditsStayOnHeldVoicesWhenProgramChanges() throws {
    let bank = try Fixture.bank(), config = MIDIConfiguration(profile: .sc88)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    let ref = try Synthesizer(soundFont: bank, configuration: config)
    s.send(userTone() + userRow(5, 1) + userPC + [0x90, 69, 110])
    ref.send(Wire.select(0, 3, 1) + partMod(2, -63) + [0x90, 69, 110])
    #expect(s.render(frames: 801) == ref.render(frames: 801))
    s.send(userRow(5, 127) + userRow(2, 0))
    #expect(s.selection()?.target == concert)
    #expect(s.select(bank: 0, program: 0))
    s.send(partMod(2, 1) + [0xb0, 1, 23])
    ref.send(partMod(2, -62) + [0xb0, 1, 23])
    #expect(s.render(frames: 801) == ref.render(frames: 801))
    s.send([0xb0, 120, 0, 0x90, 69, 115])
    ref.send([0xb0, 120, 0])
    #expect(ref.select(bank: 0, program: 0))
    ref.send(partMod(2, 1) + [0x90, 69, 115])
    #expect(s.render(frames: 798) == ref.render(frames: 798))
}

@Test func gsUserToneSnapshotRebindsSourceWithRecipientBankAndPolicy() throws {
    let donor = try Synthesizer(soundFont: Fixture.bank(), configuration: .init(profile: .sc88Pro))
    donor.send(userTone() + userRow(5, 52) + userPC)
    let saved = try donor.snapshot()
    let target = SoundFontAddress(bank: 8, program: 3)
    let config = MIDIConfiguration(profile: .sc88Pro, mappings: [
        .init(map: .sc88Pro, program: 1, target: target)
    ])
    let receiver = try Synthesizer(soundFont: Wire.combined(), configuration: config)
    try receiver.restore(saved)
    #expect(receiver.selection()?.target == target)
    #expect(receiver.selection()?.resolution == .rule)
    #expect(receiver.noteTarget(key: 69, velocity: 100)?.preset == target)
    let ref = try Synthesizer(soundFont: receiver.soundFont, configuration: config)
    ref.send(Wire.select(8, 3, 3) + partMod(2, -12) + [0x90, 69, 100])
    receiver.send([0x90, 69, 100])
    #expect(receiver.render(frames: 952) == ref.render(frames: 952))
}

@Test func gsUserTonePreparesAndPlaysAnAddressedSourceInTheLiveQueue() throws {
    let bank = try Fixture.bank(), config = MIDIConfiguration(profile: .sc88Pro)
    let rows = [userRow(0, 3), userRow(1, 0), userRow(2, 1), userRow(5, 28)]
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: rows.flatMap { $0 } + userPC),
        .init(time: 0, bytes: [0x90, 69, 110])
    ], duration: 0.01)
    #expect(try bank.requiredPresets(for: file, configuration: config).contains(octave))
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    for edit in rows { try #require(live.sendSystemExclusive(edit)) }
    #expect(live.send(0xb0, 0, 64))
    #expect(live.send(0xb0, 32, 3))
    #expect(live.send(0xc0, 9))
    #expect(live.send(0x90, 69, 110))
    var actual = [Float](repeating: .nan, count: 774)
    actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    let ref = try Synthesizer(soundFont: bank, configuration: config)
    ref.send(Wire.select(0, 3, 1) + partMod(2, -36) + [0x90, 69, 110])
    #expect(actual.contains { $0 != 0 } && actual == ref.render(frames: 387))
    #expect(live.overruns == 0)
}
