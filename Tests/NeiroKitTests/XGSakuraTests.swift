// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func sakuraSource(_ pc: Int, _ label: String, omit: Int = -1) -> Fixture.Patch {
    let zones = (27...84).filter { $0 != omit }.map { k in
        Fixture.Zone(generators: [(43, k * 257), (41, 0)])
    }
    return Fixture.Patch(name: label, bank: 128, program: pc, zones: zones)
}

private let standardForSakura = sakuraSource(0, "Standard")
private let asianSet = sakuraSource(52, "Asia")
private let sakuraSelect = Wire.select(126, 0, 32, channel: 9)

private func sakuraBank(_ extra: [Fixture.Patch] = []) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, standardForSakura] + extra))
}

@Test func xgProtectedPartAcceptsBothKitBanksOnProgramChange() throws {
    let bank = try sakuraBank([Wire.patch(126, 0, "XG SFX 1"), Wire.patch(128, 8, "Room")])
    let s = try Synthesizer(soundFont: bank)
    for port in [MIDIPort.a, .b] {
        s.send(Wire.xgOn)
        let initial = try #require(s.selection(channel: 9, port: port))
        s.send([0xb9, 0, 126, 32, 33], port: port)
        #expect(s.selection(channel: 9, port: port) == initial)
        s.send([0xc9, 0], port: port)
        let effect = try #require(s.selection(channel: 9, port: port))
        #expect(effect.kind == .sfxKit && effect.msb == 126 && effect.lsb == 0)
        #expect(effect.target == .init(bank: 126, program: 0))
        // Neither an unused bank nor a melody can escape the guard.
        for msb: UInt8 in [0, 33, 64, 82, 125] {
            s.send(Wire.select(msb, 1, 0, channel: 9), port: port)
            #expect(s.selection(channel: 9, port: port) == effect)
        }
        s.send(Wire.select(127, 0, 8, channel: 9), port: port)
        #expect(s.selection(channel: 9, port: port)?.target == .init(bank: 128, program: 8))
        let other: MIDIPort = port == .a ? .b : .a
        #expect(s.selection(channel: 9, port: other) == initial)
    }
}

@Test func xgKitSwitchHonorsReceiveLocksAndLeavesSysExIndependent() throws {
    let bank = try sakuraBank([Wire.patch(126, 0, "XG SFX 1")])
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    let off: [UInt8] = [0xf0, 0x43, 0x10, 0x49, 0, 0, 4, 0, 0xf7]
    s.send(off + Wire.select(126, 0, 0, channel: 9))
    #expect(s.selection(channel: 9)?.kind == .drum)
    s.send(Wire.xg([8, 9, 1, 126]) + Wire.xg([8, 9, 3, 0]))
    #expect(s.selection(channel: 9)?.kind == .sfxKit)
    s.send(Wire.xg([8, 9, 1, 0]) + Wire.xg([8, 9, 3, 0]))
    #expect(s.selection(channel: 9)?.kind == .melodic)
    s.send(Wire.xgOn)
    #expect(s.selection(channel: 9)?.kind == .drum)
    s.send(Wire.select(126, 0, 0, channel: 9))
    #expect(s.selection(channel: 9)?.kind == .drum)
}

@Test func sakuraUsesNamedAsiaPercussionAndKeepsTheOriginalEditKey() throws {
    let s = try Synthesizer(soundFont: sakuraBank([asianSet]), configuration: .init(profile: .xg))
    s.send(sakuraSelect)
    let v = try #require(s.selection(channel: 9))
    #expect(v.map == .xg && v.kind == .sfxKit && v.program == 32 && v.msb == 126)
    #expect(v.target == .init(bank: 128, program: 52))
    #expect(v.resolution == .fallback && v.reason == .missingPreset)
    let keys: [UInt8] = [73, 58, 57, 56, 56, 57, 53, 53, 50, 51, 54, 60, 68, 67, 61, 69, 61, 69, 54, 54, 54, 54, 54]
    for key: UInt8 in 0...127 {
        let hit = s.noteTarget(key: key, velocity: 110, channel: 9)
        if (36...58).contains(key) {
            let expected: UInt16 = key == 46 ? 0 : 52
            #expect(hit?.preset == .init(bank: 128, program: expected))
            #expect(hit?.key == keys[Int(key) - 36])
        } else {
            #expect(hit == nil)
        }
    }
    // The Rcv Note On edit belongs to the input key, not its substitute.
    s.send(Wire.xg([0x30, 50, 0x0a, 0]))
    #expect(s.noteTarget(key: 44, velocity: 110, channel: 9)?.key == 50)
    s.send(Wire.xg([0x30, 44, 0x0a, 0]))
    #expect(s.noteTarget(key: 44, velocity: 110, channel: 9) == nil)
}

@Test func sakuraUsesRecognizedStandardDrumsWhenDedicatedKeysAreAbsent() throws {
    let taiko = Wire.patch(0, 116, "Taiko Drum", high: true)
    for bad in [sakuraSource(52, "Custom"), Wire.patch(128, 52, "ASIA"), sakuraSource(52, "ASIA", omit: 51)] {
        let s = try Synthesizer(soundFont: sakuraBank([bad, taiko]), configuration: .init(profile: .xg))
        s.send(sakuraSelect)
        #expect(s.selection(channel: 9)?.target == .init(bank: 128, program: 0))
        for (key, target): (UInt8, UInt8) in [(36, 52), (45, 37), (47, 43), (48, 45), (49, 47), (58, 56)] {
            #expect(s.noteTarget(key: key, velocity: 110, channel: 9)?.key == target)
        }
        #expect(s.noteTarget(key: 44, velocity: 110, channel: 9)?.preset == .init(bank: 0, program: 116))
    }
    let s = try Synthesizer(soundFont: sakuraBank([Wire.patch(0, 116, "Custom")]),
                            configuration: .init(profile: .xg))
    s.send(sakuraSelect)
    #expect(s.noteTarget(key: 44, velocity: 110, channel: 9)?.key == 41)
    let unknown = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.drum]))
    let silent = try Synthesizer(soundFont: unknown, configuration: .init(profile: .xg))
    silent.send(sakuraSelect)
    #expect(silent.selection(channel: 9)?.resolution == .silent)
}

@Test func sakuraBypassesDirectSelectionsDedicatedPresetsAndUserRules() throws {
    let addr = SoundFontAddress(bank: 128, program: 52)
    for patch in [Wire.patch(126 << 7, 32, "Private"), Wire.patch(126, 32, "XG Sakura")] {
        let bank = try sakuraBank([patch, asianSet])
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
        s.send(sakuraSelect)
        #expect(s.selection(channel: 9)?.target?.bank == UInt16(patch.bank))
        #expect(s.noteTarget(key: 76, velocity: 110, channel: 9)?.key == 76)
        try #require(s.select(bank: 128, program: 52, channel: 9))
        #expect(s.noteTarget(key: 44, velocity: 110, channel: 9)?.key == 44)
        for target: SoundFontAddress? in [addr, nil] {
            let rule = MIDIMapping(map: .xg, kind: .sfxKit, program: 32, target: target)
            try s.configure(.init(profile: .xg, mappings: [rule]))
            s.send(sakuraSelect)
            #expect(s.selection(channel: 9)?.resolution == .rule)
            let hit = s.noteTarget(key: 44, velocity: 110, channel: 9)
            #expect(hit?.preset == target)
            if target != nil { #expect(hit?.key == 44) }
        }
    }
    for lite in [MIDIProfile.xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: sakuraBank([asianSet]), configuration: .init(profile: lite))
        s.send(sakuraSelect)
        #expect(s.selection(channel: 9)?.target == nil)
    }
}

@Test func sakuraPreparesTheExtraTaikoAndSurvivesRestoringASharedKit() throws {
    let bank = try sakuraBank([Wire.patch(0, 116, "Taiko")])
    let config = MIDIConfiguration(profile: .xg)
    let attach = Wire.xg([8, 1, 7, 2])
    let hit: [UInt8] = [0x91, 44, 110]
    let file = try MIDIFile(events: [attach, sakuraSelect, hit].map {
        MIDIFile.Event(time: 0, bytes: $0, port: 0)
    }, duration: 0.03)
    let patches = try bank.requiredPresets(for: file, configuration: config)
    #expect(patches.contains(.init(bank: 0, program: 116)))
    let ready = try bank.preparing(for: file, configuration: config)
    let full = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    let restored = try Synthesizer(soundFont: bank, sampleRate: 48_000)
    full.send(attach + sakuraSelect)
    let state = try full.snapshot()
    try restored.restore(state)
    #expect(try restored.snapshot() == state)
    #expect(restored.selection(channel: 1) == full.selection(channel: 9))
    #expect(restored.noteTarget(key: 44, velocity: 110, channel: 1)?.preset.program == 116)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    #expect(live.sendSystemExclusive(attach))
    #expect(live.send(0xb9, 0, 126))
    #expect(live.send(0xb9, 32, 0))
    #expect(live.send(0xc9, 32))
    #expect(live.send(0x91, 44, 110))
    full.send(hit)
    restored.send(hit)
    var out = [Float](repeating: .nan, count: 2 * 967)
    out.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    #expect(out == full.render(frames: 967))
    #expect(out == restored.render(frames: 967))
    #expect(peak(out) > 0)
    #expect(live.overruns == 0)
}
