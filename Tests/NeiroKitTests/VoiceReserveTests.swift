// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func instrument(_ profile: MIDIProfile, _ count: Int, layers: Int = 1, group: Int = 0) throws -> Synthesizer {
    let zone = Fixture.Zone(generators: Fixture.base + [(57, group), (53, 0)])
    let data = Fixture.sf2(zones: Array(repeating: zone, count: layers))
    return try Synthesizer(soundFont: Fixture.bank(data), sampleRate: 44_000, polyphony: count,
                           configuration: .init(profile: profile))
}

private func xg(_ part: UInt8, _ amount: UInt8) -> [UInt8] {
    Wire.xg([8, part, 0, amount])
}

private var clearXG: [UInt8] { (0..<32).flatMap { xg($0, 0) } }

private func gs(_ counts: [UInt8], remote: Bool = false) -> [UInt8] {
    Wire.gs([remote ? 0x50 : 0x40, 1, 0x10] + counts + Array(repeating: 0, count: 16 - counts.count))
}

@Test func xgReserveBorrowsFreeLayersAndProtectsTheLastOnesWhenFull() throws {
    let s = try instrument(.xg, 4)
    s.send(clearXG + xg(0, 2))
    // A1 holds two notes. A2 can borrow everything else.
    s.send([0x90, 60, 100, 62, 100, 0x91, 64, 110, 65, 110])
    #expect(s.activeVoices == 4)
    s.send([0x91, 67, 110, 69, 110, 70, 110])
    s.send([0xb1, 120, 0])
    #expect(s.activeVoices == 2)
    s.send([0xb0, 120, 0])
    s.send([0x91, 60, 100, 62, 100, 64, 100, 65, 100])
    #expect(s.activeVoices == 4)
    s.send([0x90, 69, 96, 71, 96, 0x92, 74, 127, 0xb1, 120, 0])
    #expect(s.activeVoices == 3)
    s.send([0xb0, 120, 0])
    #expect(s.activeVoices == 1)
}

@Test func xgReserveCountsSF2LayersAndPreservesAnExclusiveClass() throws {
    for group: Int in [0, 3] {
        let s = try instrument(.xg, 4, layers: 2, group: group)
        s.send(clearXG + xg(0, 2) + xg(1, 2))
        s.send([0x90, 60, 110, 0x91, 61, 110])
        #expect(s.activeVoices == 4)
        s.send([0x92, 64, 100, 0xb2, 120, 0])
        #expect(s.activeVoices == 4)
        // A new A1 note still replaces that part's own layers.
        s.send([0x90, 65, 110, 0x80, 60, 0])
        _ = s.render(frames: 2000)
        #expect(s.activeVoices == 4)
        s.send([0x80, 65, 0])
        _ = s.render(frames: 2000)
        #expect(s.activeVoices == 2)
    }
}

@Test func xgReserveUsesTheReceivingPartAndCrossesPortBoundaries() throws {
    let s = try instrument(.xg, 3)
    s.send(clearXG + xg(31, 1) + Wire.xg([8, 31, 4, 30]))
    s.send(Wire.xg([8, 30, 4, 127]))
    let state = try s.snapshot()
    for _ in 0...1 {
        s.send([0x9e, 69, 100], port: .b)
        s.send([0x90, 52, 100, 53, 100, 54, 100, 55, 100, 0xb0, 120, 0])
        #expect(s.activeVoices == 1)
        try s.restore(state)
    }
}

@Test func xgReserveValidatesTheSumAndUsesDefaultsAfterReset() throws {
    let s = try instrument(.xg, 64)
    let original = try s.snapshot()
    #expect(original.first == 1)
    // 30 pitched parts reserve two slots each on the MU100.
    s.send(xg(9, 5) + xg(25, 65))
    #expect(try s.snapshot() == original)
    s.send(xg(9, 4))
    let full = try s.snapshot()
    #expect(full.first == 2 && full.count == original.count + 38 + 4 + 32)
    s.send(xg(25, 1) + xg(4, 3))
    #expect(try s.snapshot() == full)
    s.send(xg(4, 1) + xg(25, 1))
    #expect(try s.snapshot() != full)
    s.send(Wire.xgOn)
    #expect(try s.snapshot() == original)
    // No edits needed to protect the first two A1 notes.
    s.send([0x90, 60, 100, 61, 100])
    for k: UInt8 in 20...84 { s.send([0x99, k, 99]) }
    s.send([0xb9, 120, 0])
    #expect(s.activeVoices == 2)
}

@Test func sc55ReserveUsesGSBlockOrderAndPriority() throws {
    let s = try instrument(.sc55, 4)
    s.send(gs([2, 1, 1]))
    s.send([0x99, 35, 100, 36, 100, 0x90, 48, 100, 0x91, 51, 100])
    s.send([0x92, 66, 110, 0xb2, 120, 0])
    #expect(s.activeVoices == 4)
    s.send([0xb9, 120, 0])
    #expect(s.activeVoices == 2)
    // Even with no explicit reserve, the drum part outranks parts 1 and 2.
    s.send(Wire.gsReset + gs([]))
    s.send([0x99, 35, 100, 0x90, 50, 96, 51, 96, 0x91, 62, 100, 0x92, 63, 100])
    s.send([0xb1, 120, 0])
    #expect(s.activeVoices == 4)
    s.send([0xb9, 120, 0])
    #expect(s.activeVoices == 3)
}

@Test func sc55ReserveValidatesCompleteBlocksAndKeepsGroupsSeparate() throws {
    let s = try instrument(.sc55, 64)
    let original = try s.snapshot()
    let valid = gs([3, 0, 0, 0, 0, 0, 0, 0, 0, 3, 3, 3, 2, 2, 2, 2])
    s.send(gs([24, 1]) + Wire.gs([0x40, 1, 0x10, 1]))
    var bad = valid
    bad[bad.count - 2] ^= 1
    s.send(bad)
    #expect(try s.snapshot() == original)
    s.send(valid)
    let edited = try s.snapshot()
    #expect(edited.count == original.count + 38 + 4 + 32)
    #expect(Array(edited.suffix(32).prefix(10)) == [0, 0, 0, 0, 0, 0, 0, 0, 3, 3])
    #expect(Array(edited.suffix(16).prefix(4)) == [6, 2, 2, 2])
    s.send(gs([0, 24], remote: true))
    let both = try s.snapshot()
    #expect(Array(both.suffix(16).prefix(4)) == [24, 0, 0, 0])
    try s.restore(both)
    #expect(try s.snapshot() == both)
    s.send(Wire.gsReset)
    #expect(try s.snapshot() == original)
}

@Test func partReservationsRespectProfilesAndVerySmallHostPools() throws {
    for p in [MIDIProfile.gm, .xgLite, .xgLiteExtended, .sc88Pro, .sc55Map, .mt32] {
        let s = try instrument(p, 1)
        let before = try s.snapshot()
        s.send(gs([2, 2]) + xg(0, 1))
        #expect(try s.snapshot() == before)
    }
    let s = try instrument(.xg, 1)
    s.send([0x90, 60, 100, 0x91, 61, 100, 0xb0, 120, 0])
    #expect(s.activeVoices == 1)
}
