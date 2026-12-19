// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

// Build an original minimal Internal dump, including the two-byte length.
// This message fits the live SysEx queue even when delivered as one event.
func vlSlotMessage(_ slot: UInt8, _ bank: UInt8, _ program: UInt8, device: UInt8 = 0,
                   length: Int = 163, model: UInt8 = 0x57, mode: UInt8 = 2) -> [UInt8] {
    var voice = [UInt8](repeating: 0, count: length)
    for i in 0..<8 { voice[i] = 32 }
    voice[8] = 127
    voice[9] = mode
    voice[59] = bank
    voice[60] = program
    let body: [UInt8] = [UInt8(length >> 7), UInt8(length & 127), 0x40, 0, slot] + voice
    let check = (0 &- body.reduce(0, &+)) & 127
    return [0xf0, 0x43, device, model] + body + [check, 0xf7]
}

private func slotBank() throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.high, Wire.patch(0, 56, "Trumpet"), Wire.patch(0, 71, "Clarinet"),
        Wire.patch(33 << 7, 27, "Preset source"), Wire.patch(33 << 7 | 2, 4, "Custom", high: true),
        Wire.patch(33 << 7 | 3, 13, "Explicit slot")
    ]))
}

@Test func vlSlotsFollowSourceBanksWithoutGuessingCustomSounds() throws {
    var config = MIDIConfiguration(profile: .xg)
    config.useGMForMissingVL = true
    let s = try Synthesizer(soundFont: slotBank(), configuration: config)
    s.send(Wire.select(33, 3, 0))
    #expect(s.selection()?.target == nil)
    s.send(vlSlotMessage(0, 2, 0))
    #expect(s.selection()?.target == nil)
    s.send(vlSlotMessage(0, 2, 4))
    #expect(s.selection()?.target == .init(bank: 33 << 7 | 2, program: 4))
    s.send(vlSlotMessage(0, 0, 27))
    #expect(s.selection()?.target == .init(bank: 33 << 7, program: 27))
    s.send(vlSlotMessage(0, 1, 4))
    let choice = try #require(s.selection())
    #expect(choice.kind == .vl && choice.msb == 33 && choice.lsb == 3 && choice.program == 0)
    #expect(choice.resolution == .fallback && choice.reason == .missingPreset)
    #expect(choice.target == .init(bank: 0, program: 56))
    s.send(vlSlotMessage(13, 1, 4) + Wire.select(33, 3, 13))
    #expect(s.selection()?.target == .init(bank: 33 << 7 | 3, program: 13))
    #expect(s.selection()?.resolution == .exact)
    s.send(vlSlotMessage(63, 1, 98) + Wire.select(33, 3, 63))
    #expect(s.selection()?.target == .init(bank: 0, program: 71))
    s.send(Wire.select(33, 3, 64))
    #expect(s.selection()?.target == nil)
}

@Test func vlSlotEditsKeepHeldVoicesAndPendingBanks() throws {
    let bank = try slotBank()
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: .xg))
    let control = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: .init(profile: .xg))
    for player in [s, control] {
        player.send(vlSlotMessage(4, 0, 27) + Wire.select(33, 3, 4))
        player.send([0xb0, 91, 0, 0x90, 69, 110, 0xb0, 32, 0])
    }
    #expect(s.render(frames: 123) == control.render(frames: 123))
    s.send(vlSlotMessage(4, 2, 4), port: .b)
    #expect(s.selection()?.target != control.selection()?.target)
    let heard = s.render(frames: 4096)
    #expect(heard == control.render(frames: 4096) && heard.contains { $0 != 0 })
    s.send([0xc0, 27])
    #expect(s.selection()?.lsb == 0 && s.selection()?.target?.bank == 33 << 7)
}

@Test func vlSlotRulesAndMutesSurviveSnapshotRebinding() throws {
    let bank = try slotBank()
    let target = SoundFontAddress(bank: 0, program: 1)
    let rules: [MIDIMapping] = [
        .init(map: .xg, kind: .vl, variation: 2, program: 0, target: target),
        .init(map: .xg, kind: .vl, variation: 3, program: 1, target: nil),
        .init(map: .xg, kind: .vl, variation: 2, program: 4, target: nil)
    ]
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg, mappings: rules))
    s.send(vlSlotMessage(0, 2, 0) + vlSlotMessage(1, 2, 0) + vlSlotMessage(2, 2, 4))
    for ch: UInt8 in 0...2 {
        s.send(Wire.select(33, 3, ch, channel: ch))
        #expect(s.selection(channel: ch)?.target == (ch == 0 ? target : nil))
        #expect(s.selection(channel: ch)?.resolution == .rule)
    }
    let saved = try s.snapshot()
    let r = try Synthesizer(soundFont: bank)
    try r.restore(saved)
    #expect(r.selection()?.target == nil)
    #expect(r.selection(channel: 2)?.target == .init(bank: 33 << 7 | 2, program: 4))
    try r.configure(.init(mappings: rules))
    try r.restore(saved)
    #expect(try r.snapshot() == saved)
    r.send(Wire.gm)
    let gm = try r.snapshot()
    r.reset()
    try r.restore(gm)
    r.send(Wire.xgOn + Wire.select(33, 3, 0))
    #expect(r.selection()?.target == target)
    r.send(Wire.xg([0, 0, 0x7f, 0]) + Wire.select(33, 3, 0))
    #expect(r.selection()?.target == nil)
    try r.restore(saved)
    r.reset()
    r.send(Wire.xgOn + Wire.select(33, 3, 0))
    #expect(r.selection()?.target == nil)
}

@Test func vlSlotsRejectInvalidOrForeignBlocksWithoutPartialWrites() throws {
    let s = try Synthesizer(soundFont: slotBank(), configuration: .init(profile: .xg, deviceNumber: 2))
    let good = vlSlotMessage(5, 0, 27, device: 2)
    let next = vlSlotMessage(5, 2, 4, device: 2)
    s.send(good + Wire.select(33, 3, 5))
    // End the pending Program Change running status. A rejected
    // SysEx still terminates it under the MIDI byte-stream rules.
    s.send(0xf7)
    let before = try s.snapshot()
    var checksum = next, size = next, text = next, addr = next
    checksum[checksum.count - 2] ^= 1
    size[5] &-= 1
    size[size.count - 2] = (size[size.count - 2] + 1) & 127
    text[9] = 31
    text[10] = 33
    addr[6] = 63
    addr[7] = 1
    for invalid in [checksum, size, text, addr, vlSlotMessage(5, 2, 4), vlSlotMessage(64, 2, 4, device: 2),
                    vlSlotMessage(5, 3, 4, device: 2), vlSlotMessage(5, 2, 4, device: 2, length: 162),
                    vlSlotMessage(5, 2, 4, device: 2, length: 164), vlSlotMessage(5, 2, 4, device: 2, mode: 3),
                    vlSlotMessage(5, 2, 4, device: 2, model: 0x4c)] {
        s.send(invalid)
        #expect(try s.snapshot() == before)
    }
    s.send(Array(next.prefix(67)))
    let partial = try s.snapshot()
    let r = try Synthesizer(soundFont: slotBank(), configuration: .init(deviceNumber: 2))
    try r.restore(partial)
    r.send(Array(next.dropFirst(67)))
    #expect(r.selection()?.target == .init(bank: 33 << 7 | 2, program: 4))
    for p in [MIDIProfile.xgLite, .xgLiteExtended, .sc88Pro, .gm, .automatic] {
        let other = try Synthesizer(soundFont: slotBank(), configuration: .init(profile: p))
        let unchanged = try other.snapshot()
        other.send(vlSlotMessage(0, 0, 27))
        #expect(try other.snapshot() == unchanged)
    }
}

@Test func vlInternalVoiceParticipatesInPreparationAndLiveSystemExclusive() throws {
    let bank = try slotBank()
    let config = MIDIConfiguration(profile: .xg)
    let edit = vlSlotMessage(0, 2, 4)
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: Wire.select(33, 3, 0)),
        .init(time: 0, bytes: edit),
        .init(time: 0, bytes: [0x90, 69, 110])
    ], duration: 0.01)
    let ready = try bank.preparing(for: file, configuration: config)
    #expect(ready.presets.contains { $0.bank == 33 << 7 | 2 && $0.program == 4 })
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    #expect(live.send(0xb0, 0, 33))
    #expect(live.send(0xb0, 32, 3))
    #expect(live.send(0xc0, 0))
    #expect(live.sendSystemExclusive(edit))
    #expect(live.send(0x90, 69, 110))
    var actual = [Float](repeating: .nan, count: 822)
    actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    let ref = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    ref.send(Wire.select(33, 2, 4) + [0x90, 69, 110])
    let expected = ref.render(frames: 411)
    #expect(expected.contains { $0 != 0 } && actual == expected)
    #expect(live.overruns == 0)
}
