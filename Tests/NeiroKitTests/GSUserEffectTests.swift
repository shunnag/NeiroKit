// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private let fxAssign = Wire.gs([0x40, 0x41, 0x22, 1])
private let fxPlay: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 120]
private let eqFields: [(UInt8, UInt8)] = [(4, 64), (6, 64), (7, 24), (9, 76), (10, 24), (12, 64)]
private let fxRouting = Wire.gs([0x40, 3, 0x17, 0]) + Wire.gs([0x40, 3, 0x1b, 12])

private func fxField(_ field: UInt8, _ value: UInt8, _ slot: UInt8? = nil) -> [UInt8] {
    if let slot { return Wire.gs([0x22, field, slot, value]) }
    return Wire.gs([0x40, 3, field, value])
}

private func userEQ(_ slot: UInt8) -> [UInt8] {
    Wire.gs([0x22, 0, slot, 1, 0]) + eqFields.flatMap { fxField($0.0, $0.1, slot) }
}

private func fxRecall(_ slot: UInt8) -> [UInt8] {
    Wire.gs([0x40, 3, 0, 0x40, slot])
}

private func fxSynth(_ profile: MIDIProfile = .sc88Pro) throws -> Synthesizer {
    try Synthesizer(soundFont: Fixture.bank(), configuration: .init(profile: profile))
}

private var directEQ: [UInt8] {
    Wire.gs([0x40, 3, 0, 1, 0]) + eqFields.flatMap { fxField($0.0, $0.1) }
}

@Test func gsUserEffectRecallsEverySlotWithoutReplacingRoutingOrPartAssignments() throws {
    let s = try fxSynth(), direct = try fxSynth(), dry = try fxSynth()
    direct.send(fxAssign + fxRouting + directEQ + fxPlay)
    dry.send(fxPlay)
    let reference = direct.render(frames: 1_000)
    #expect(reference != dry.render(frames: 1_000))
    for slot: UInt8 in 0..<64 { s.send(userEQ(slot), port: .b) }
    for slot: UInt8 in 0..<64 {
        s.send(Wire.gsReset + fxAssign + fxRouting + fxRecall(slot) + fxPlay)
        #expect(s.render(frames: 1_000) == reference)
    }
}

@Test func gsUserEffectKeepsActiveParametersAndSnapshotsSeparateFromMemory() throws {
    let s = try fxSynth(), direct = try fxSynth()
    s.send(userEQ(5) + fxAssign + fxRouting + fxRecall(5))
    s.send(fxField(9, 52, 5))
    let state = try s.snapshot()
    try s.configure(.init(profile: .sc88Pro))
    try s.restore(state)
    #expect(try s.snapshot() == state)
    s.send(fxPlay)
    direct.send(fxAssign + fxRouting + directEQ + fxPlay)
    let high = direct.render(frames: 2_000)
    #expect(s.render(frames: 2_000) == high)
    s.send(Wire.gsReset + fxAssign + fxRouting + fxRecall(5) + fxPlay)
    direct.send(Wire.gsReset + fxAssign + fxRouting + directEQ + fxField(9, 52) + fxPlay)
    let low = direct.render(frames: 2_000)
    #expect(low != high)
    #expect(s.render(frames: 2_000) == low)
    s.reset()
    s.send(fxAssign + fxRouting + fxRecall(5) + fxPlay)
    #expect(s.render(frames: 2_000) != low)
}

@Test func gsUserEffectAcceptsParametersBeforeSourceAndResetsAcrossAlgorithms() throws {
    let s = try fxSynth(), direct = try fxSynth()
    for edit in eqFields { s.send(fxField(edit.0, edit.1, 2)) }
    s.send(fxField(3, 127, 2))
    s.send(Wire.gs([0x22, 0, 2, 1, 0]))
    s.send(fxAssign + fxRecall(2) + fxPlay)
    direct.send(fxAssign + directEQ + fxPlay)
    #expect(s.render(frames: 3_098) == direct.render(frames: 3_098))
    s.send(Wire.gs([0x22, 0, 2, 1, 0x56]))
    s.send(fxField(4, 12, 2) + fxField(0x12, 127, 2))
    s.send(Wire.gsReset + fxAssign + fxRecall(2) + fxPlay)
    direct.send(Wire.gsReset + fxAssign + Wire.gs([0x40, 3, 0, 1, 0x56]))
    direct.send(fxField(4, 12) + fxField(0x12, 127) + fxPlay)
    #expect(s.render(frames: 7_991) == direct.render(frames: 7_991))
}

@Test func gsUserEffectKeepsInsertionOnModuleAAndUserMemoryCommon() throws {
    let s = try fxSynth(), direct = try fxSynth()
    let two = Wire.gs([0, 0, 0x7f, 1])
    s.send(two)
    s.send(userEQ(1), port: .b)
    let before = try s.snapshot()
    s.send(fxAssign + fxRecall(1), port: .b)
    #expect(try s.snapshot() == before)
    s.send(fxAssign + fxRecall(1) + fxPlay)
    direct.send(two + fxAssign + directEQ + fxPlay)
    #expect(s.render(frames: 1_429) == direct.render(frames: 1_429))
}

@Test func gsUserEffectEnforcesTypeAndParameterSizesBoundsAndReceiver() throws {
    let s = try fxSynth()
    s.send(userEQ(1))
    let saved = try s.snapshot()
    for bytes: [UInt8] in [
        [0x22, 0, 1, 1], [0x22, 1, 1, 0], [0x22, 0, 1, 0x40, 1], [0x22, 0, 64, 1, 0],
        [0x22, 0, 1, 0x7f, 1], [0x22, 2, 1, 127], [0x22, 3, 1, 2], [0x22, 9, 1, 51],
        [0x22, 9, 1, 64, 64], [0x22, 0x17, 1, 127], [0x22, 0x16, 64, 0]
    ] {
        s.send(Wire.gs(bytes))
        #expect(try s.snapshot() == saved)
    }
    for profile: MIDIProfile in [.gm, .sc55, .sc55Map, .sc88, .xg, .xgLite, .xgLiteExtended, .mt32] {
        let other = try fxSynth(profile)
        let before = try other.snapshot()
        other.send(userEQ(0))
        #expect(try other.snapshot() == before)
    }
}

@Test func gsUserEffectLiveEditsAndRecallMatchTheSerialPatch() throws {
    let bank = try Fixture.bank(), profile = MIDIConfiguration(profile: .sc88Pro)
    let ready = try bank.preparing([.init(bank: 0, program: 0)])
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: profile)
    try #require(live.sendSystemExclusive(Wire.gs([0x22, 0, 63, 1, 0])))
    for (address, value) in eqFields {
        try #require(live.sendSystemExclusive(fxField(address, value, 63)))
    }
    try #require(live.sendSystemExclusive(fxAssign))
    try #require(live.sendSystemExclusive(fxRecall(63)))
    #expect(live.send(0x90, 69, 121))
    var actual = [Float](repeating: .nan, count: 2_202)
    actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    let direct = try Synthesizer(soundFont: bank, configuration: profile)
    direct.send(fxAssign + directEQ + [0x90, 69, 121])
    #expect(actual.contains { $0 != 0 } && actual == direct.render(frames: 1_101))
    #expect(live.overruns == 0)
}
