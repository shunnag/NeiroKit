// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func drumBank() throws -> SoundFont {
    let programs = [0, 1, 2, 8, 9, 10, 11, 16, 24, 25, 26, 27, 28, 29, 30,
                    32, 40, 48, 49, 50, 52, 53, 56, 57, 58, 127]
    return try Fixture.bank(Fixture.sf2(patches: [Fixture.piano] + programs.map {
        Wire.patch(128, $0, "Drum \($0)")
    }))
}

// The test preset loops every key and has no SF2 exclusive class.
private func joined(_ s: Synthesizer, _ a: UInt8, _ b: UInt8, _ program: UInt8,
                    _ edit: [UInt8] = [], _ port: MIDIPort = .a) -> Bool {
    s.reset()
    s.send([0xc9, program], port: port)
    #expect(s.selection(channel: 9, port: port)?.target?.program == UInt16(program))
    s.send(edit, port: port)
    s.send([0x99, a, 117], port: port)
    _ = s.render(frames: 100)
    #expect(s.activeVoices == 1)
    s.send([0x99, b, 119], port: port)
    _ = s.render(frames: 512)
    #expect((1...2).contains(s.activeVoices))
    return s.activeVoices == 1
}

@Test func gsDrumGroupsRespectDifferencesBetweenMaps() throws {
    let bank = try drumBank()
    for profile: MIDIProfile in [.sc55, .sc55Map, .sc88, .sc88Pro] {
        let s = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        let later = profile == .sc88 || profile == .sc88Pro
        for (a, b): (UInt8, UInt8) in [(42, 44), (44, 46), (71, 72), (78, 79), (80, 81), (86, 87)] {
            #expect(joined(s, a, b, 0))
        }
        #expect(joined(s, 73, 74, 8) == (profile != .sc55Map))
        #expect(joined(s, 29, 30, 0) == later)
        #expect(joined(s, 80, 81, 25) == (profile != .sc88Pro))
        #expect(joined(s, 41, 42, 56) == (profile != .sc55))
        #expect(joined(s, 31, 32, 56) == later)
        #expect(!joined(s, 42, 44, 48))
        #expect(joined(s, 27, 29, 48))
        #expect(!joined(s, 42, 71, 0))
        if !later {
            #expect(joined(s, 42, 46, 127))
            #expect(!joined(s, 42, 44, 127))
        }
    }
}

@Test func gsDrumGroupsUseTheSelectedSpecialKit() throws {
    let s = try Synthesizer(soundFont: drumBank(), configuration: .init(profile: .sc88Pro))
    for pair: (UInt8, UInt8) in [(51, 52), (81, 82), (87, 88), (89, 90), (91, 92), (93, 94)] {
        #expect(joined(s, pair.1, pair.0, 49))
    }
    for pair: (UInt8, UInt8) in [(47, 48), (62, 63), (64, 65), (70, 72), (78, 79), (83, 84), (85, 86)] {
        #expect(joined(s, pair.0, pair.1, 52))
    }
    for pair: (UInt8, UInt8) in [(35, 60), (61, 68), (69, 62)] {
        #expect(joined(s, pair.1, pair.0, 53))
    }
    #expect(!joined(s, 34, 35, 53))
    #expect(!joined(s, 61, 69, 53))
    for program: UInt8 in [49, 50, 52, 57, 58] {
        #expect(!joined(s, 46, 42, program))
    }
    for program: UInt8 in [1, 2, 8, 9, 10, 11, 16, 24, 25, 26, 27, 28, 29, 30, 32, 40] {
        #expect(joined(s, 42, 44, program))
    }
}

@Test func gsDrumGroupsFollowKitEditsAndPortSelection() throws {
    let s = try Synthesizer(soundFont: drumBank(), configuration: .init(profile: .sc88Pro))
    let user = Wire.gs([0x41, 3, 80, 0])
    let remote = Wire.gs([0x51, 3, 80, 0])
    #expect(!joined(s, 80, 81, 0, user))
    #expect(joined(s, 80, 81, 0, remote))
    #expect(!joined(s, 80, 81, 0, user, .b))
    #expect(joined(s, 80, 81, 0, remote, .b))
    #expect(joined(s, 42, 60, 0, Wire.gs([0x41, 3, 60, 1])))
    #expect(!joined(s, 29, 30, 0, Wire.select(0, 1, 0, channel: 9)))
    #expect(joined(s, 29, 30, 0, Wire.select(0, 2, 0, channel: 9)))
    // Keep a user's explicit zero on a retained kit, including restore.
    s.reset()
    s.send(user + [0xc9, 122])
    #expect(s.selection(channel: 9)?.resolution == .retained)
    let saved = try s.snapshot()
    s.reset()
    try s.restore(saved)
    s.send([0x99, 80, 110, 81, 105])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.reset()
    #expect(s.select(bank: 128, program: 0, channel: 9))
    s.send([0x99, 80, 110, 81, 105])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
}

@Test func gsDrumGroupsUseTheFirstListenerMapForAnUnusedSetup() throws {
    let s = try Synthesizer(soundFont: drumBank(), configuration: .init(profile: .sc88Pro))
    let join = Wire.gs([0x40, 0x11, 0x15, 2])
    // Pre-edits on map 2 survive attaching the first part to the same kit.
    s.send(Wire.gs([0x41, 0x13, 29, 0]) + join)
    s.send([0x90, 29, 100, 30, 100])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.reset()
    s.send(Wire.gs([0x40, 0x41, 1, 1]) + join)
    #expect(s.selection()?.map == .sc55Map)
    s.send([0x90, 29, 100, 30, 100])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 2)
    s.send(Wire.gsReset)
    #expect(s.selection()?.map == .sc55Map)
    #expect(s.selection(channel: 9)?.map == .sc88Pro)
    s.send([0x99, 29, 100, 30, 100])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 1)
}
