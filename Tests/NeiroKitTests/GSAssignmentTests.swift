// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func assign(_ value: UInt8, block: UInt8 = 1, remote: Bool = false) -> [UInt8] {
    Wire.gs([remote ? 0x50 : 0x40, 0x10 | block, 0x14, value])
}

private func strike(_ s: Synthesizer, times: Int, channel: UInt8 = 0, key: UInt8 = 60, port: MIDIPort = .a) {
    for _ in 0..<times {
        s.send([0x90 | channel, key, 104], port: port)
        _ = s.render(frames: 300)
    }
}

@Test func gsAssignmentInitializesFromTheMapOnEachPort() throws {
    let bank = try Fixture.bank()
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        let drumCount = profile == .sc55 || profile == .sc55Map ? 1 : 2
        for port: MIDIPort in [.a, .b] {
            s.reset()
            strike(s, times: 4, channel: 9, key: 38, port: port)
            #expect(s.activeVoices == drumCount)
            strike(s, times: 4, port: port)
            #expect(s.activeVoices == drumCount + 2)
        }
        s.reset()
        s.send(assign(2) + Wire.gsReset)
        strike(s, times: 3)
        #expect(s.activeVoices == 2)
    }
}

@Test func gsAssignModeOverridesArePerPartAndSurviveRestore() throws {
    let s = try Fixture.synth(polyphony: 32)
    let remote = Wire.gs([0, 0, 0x7f, 1])
    for mode: UInt8 in 0...2 {
        let matches = [1, 2, 4][Int(mode)]
        s.reset()
        s.send(remote + assign(mode) + assign(2, block: 2) + assign(0, remote: true))
        s.send(assign(3) + Wire.gs([0x40, 0x11, 0x14, 0, 0]))
        let saved = try s.snapshot()
        s.send(Wire.xgOn)
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        strike(s, times: 4)
        strike(s, times: 4, channel: 1)
        strike(s, times: 4, port: .b)
        #expect(s.activeVoices == matches + 4 + 1)
        s.send(Wire.gsReset, port: .b)
        #expect(s.activeVoices == matches + 4)
        strike(s, times: 4, port: .b)
        #expect(s.activeVoices == matches + 4 + 2)
    }
}

@Test func gsLimitedMultiKeepsEachLayerOfTheMostRecentKeyPress() throws {
    let zones = (0...1).map { Fixture.Zone(generators: Fixture.base + [(53, $0)]) }
    let s = try Fixture.synth(Fixture.sf2(zones: zones))
    s.send(Wire.gsReset)
    strike(s, times: 3)
    strike(s, times: 1, key: 72)
    #expect(s.activeVoices == 6)
    s.send([0x80, 60, 0])
    _ = s.render(frames: 1_200)
    #expect(s.activeVoices == 4)
    s.send([0x90, 60, 0])
    _ = s.render(frames: 1_200)
    #expect(s.activeVoices == 2)
    s.send([0x80, 72, 0])
    _ = s.render(frames: 1_200)
    #expect(s.activeVoices == 0)
}

@Test func gsLimitedMultiLimitsPedalTailsAndRespectsGroupsAndMono() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset + [0xb0, 64, 127])
    for _ in 0..<5 {
        strike(s, times: 1)
        s.send([0x80, 60, 0])
    }
    #expect(s.activeVoices == 2)
    s.send([0xb0, 64, 0])
    _ = s.render(frames: 1_200)
    #expect(s.activeVoices == 0)
    s.send([0xb0, 126, 1])
    strike(s, times: 3)
    strike(s, times: 2, key: 72)
    #expect(s.activeVoices == 1)
    for mode: UInt8 in 0...2 {
        s.send(Wire.gsReset + assign(mode, block: 0))
        strike(s, times: 1, channel: 9, key: 46)
        strike(s, times: 1, channel: 9, key: 42)
        #expect(s.activeVoices == 1)
    }
}

@Test func gsLimitedMultiSkipsVelocityGapsAndShortensExistingTails() throws {
    let zone = Fixture.Zone(generators: [(44, 90 | (120 << 8))] + Fixture.base + [(53, 0)])
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    s.send(Wire.gsReset)
    strike(s, times: 2)
    s.send([0x90, 60, 80])
    _ = s.render(frames: 300)
    #expect(s.activeVoices == 2)
    // Less than 5 ms left on the first note. A new strike must not
    // restart the tail at the full fade length.
    s.send([0x80, 60, 0])
    _ = s.render(frames: 600)
    s.send([0x90, 60, 100])
    _ = s.render(frames: 110)
    #expect(s.activeVoices == 2)
}

@Test func gsAssignmentDoesNotChangeGMOrXG() throws {
    let bank = try Fixture.bank()
    for p: MIDIProfile in [.gm, .automatic, .xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: p))
        let unrestricted = p == .gm || p == .automatic
        s.send(Wire.xg([8, 0, 6, 3]))
        strike(s, times: 4)
        #expect(s.activeVoices == (unrestricted ? 4 : 1))
        s.reset()
        let state = try s.snapshot()
        s.send(Wire.gsReset + assign(2))
        try s.restore(state)
        strike(s, times: 4)
        #expect(s.activeVoices == (unrestricted ? 4 : 1))
        if p == .xg {
            s.reset()
            s.send(Wire.xg([8, 0, 6, 1]))
            strike(s, times: 4)
            #expect(s.activeVoices == 4)
        }
    }
}
