// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func kitRow(_ field: UInt8, _ value: UInt8, key: UInt8 = 69, set: UInt8 = 0) -> [UInt8] {
    Wire.gs([0x21, set << 4 | field, key, value])
}

private func kitSource(_ program: UInt8, _ note: UInt8, key: UInt8 = 69,
                       set: UInt8 = 0, map: UInt8 = 3) -> [UInt8] {
    kitRow(10, map, key: key, set: set) + kitRow(11, program, key: key, set: set) +
        kitRow(12, note, key: key, set: set)
}

private let userSet = Wire.select(0, 3, 64, channel: 9)
private let setAnalog = SoundFontAddress(bank: 128, program: 25)
private let setRoom = SoundFontAddress(bank: 128, program: 8)
private let setStandard = SoundFontAddress(bank: 128, program: 0)

private func drumHit(_ s: Synthesizer, _ note: UInt8 = 69, _ port: MIDIPort = .a) -> MIDINoteTarget? {
    s.noteTarget(key: note, velocity: 110, channel: 9, port: port)
}

@Test func gsUserKitUsesTheSourceMapProgramAndNotePerStrike() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88Pro))
    s.send(Wire.gs([0, 0, 0x7f, 1]))
    s.send(kitSource(25, 48) + kitSource(8, 60, key: 70, map: 1), port: .b)
    s.send(kitSource(8, 73, set: 1, map: 2))
    s.send(userSet)
    s.send(Wire.select(0, 2, 65, channel: 9), port: .b)
    #expect(s.selection(channel: 9)?.resolution == .alias)
    #expect(drumHit(s)?.preset == setAnalog && drumHit(s)?.key == 48)
    #expect(drumHit(s, 70)?.preset == setRoom && drumHit(s, 70)?.key == 60)
    #expect(drumHit(s, 60)?.preset == setStandard && drumHit(s, 60)?.key == 60)
    #expect(drumHit(s, 69, .b)?.preset == setRoom && drumHit(s, 69, .b)?.key == 73)
    s.send(Wire.select(0, 1, 65, channel: 9))
    #expect(s.selection(channel: 9)?.resolution == .retained)
    #expect(drumHit(s)?.preset == setAnalog)
    s.send(Wire.select(1, 2, 65, channel: 9))
    #expect(s.selection(channel: 9)?.resolution == .retained)
    #expect(drumHit(s)?.preset == setAnalog)
    s.send(Wire.select(0, 3, 65, channel: 9))
    #expect(drumHit(s)?.preset == setRoom)
    s.send(kitRow(8, 0, set: 1), port: .b)
    #expect(drumHit(s) == nil && drumHit(s, 69, .b) == nil)
    s.send(userSet)
    #expect(drumHit(s)?.preset == setAnalog)
}

@Test func gsUserKitSeparatesIncompleteSourcesFromUnassignedKeys() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88))
    s.send(kitRow(11, 25) + userSet)
    #expect(drumHit(s) == nil && drumHit(s, 68)?.preset == setStandard)
    s.send(kitRow(12, 48))
    #expect(drumHit(s) == nil)
    s.send(kitRow(10, 2))
    #expect(drumHit(s)?.preset == setAnalog)
    s.send(kitRow(11, 64))
    #expect(drumHit(s) == nil)
    s.send(kitRow(11, 127))
    #expect(drumHit(s) == nil)
    s.send(kitRow(11, 8))
    #expect(drumHit(s)?.preset == setRoom)
}

@Test func gsUserKitRespectsPerMapAndWholeKitRulesIncludingMutes() throws {
    let config = MIDIConfiguration(profile: .sc88Pro, mappings: [
        .init(map: .sc88, kind: .drum, program: 25, target: setRoom),
        .init(map: .sc55Map, kind: .drum, program: 25, target: nil),
        .init(map: .sc88Pro, kind: .drum, program: 65, target: setAnalog)
    ])
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: config)
    s.send(kitSource(25, 48, map: 2) + kitSource(25, 49, key: 68, map: 1))
    s.send(kitSource(8, 73, set: 1) + kitRow(8, 0, set: 1) + userSet)
    #expect(drumHit(s)?.preset == setRoom && drumHit(s)?.key == 48)
    #expect(drumHit(s, 68) == nil)
    s.send([0xc9, 65])
    #expect(s.selection(channel: 9)?.resolution == .rule)
    #expect(drumHit(s)?.preset == setAnalog && drumHit(s)?.key == 69)
    #expect(s.select(bank: 128, program: 0, channel: 9))
    #expect(drumHit(s)?.preset == setStandard && drumHit(s)?.key == 69)
}

@Test func gsUserKitPitchLevelAndSendsMatchAnEditedSourceAndFollowTheInputKey() throws {
    let bank = try Wire.combined(), config = MIDIConfiguration(profile: .sc88Pro)
    let s = try Synthesizer(soundFont: bank, configuration: config)
    let ref = try Synthesizer(soundFont: bank, configuration: config)
    s.send(kitSource(25, 48))
    ref.send(Wire.select(0, 3, 25, channel: 9))
    for (row, value): (UInt8, UInt8) in [(1, 51), (2, 91), (3, 6), (4, 19), (5, 95), (6, 0), (7, 1), (8, 1), (9, 114)] {
        s.send(kitRow(row, value))
        ref.send(Wire.gs([0x41, row, 48, value]))
    }
    s.send(userSet)
    let sends: [UInt8] = [0xb9, 91, 106, 94, 88]
    s.send(sends + [0x99, 69, 110])
    ref.send(sends + [0x99, 48, 110])
    let attack = ref.render(frames: 2_216)
    #expect(attack.contains { $0 != 0 } && s.render(frames: 2_216) == attack)
    s.send(Wire.gs([0x41, 1, 69, 42]) + [0x89, 48, 0])
    ref.send(Wire.gs([0x41, 1, 48, 42]))
    #expect(s.render(frames: 733) == ref.render(frames: 733))
    s.send([0x89, 69, 0])
    ref.send([0x89, 48, 0])
    #expect(s.render(frames: 3_800) == ref.render(frames: 3_800))
    #expect(s.activeVoices == 0)
}

@Test func gsUserKitSharesWorkingCopiesAndSeparatesUserMemoryFromSetupEdits() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88Pro))
    s.send(kitSource(25, 48) + kitSource(8, 53, set: 1) + userSet)
    s.send(Wire.gs([0x40, 0x11, 0x15, 1]))
    #expect(s.noteTarget(key: 69, velocity: 110)?.preset == setAnalog)
    s.send(Wire.gs([0x41, 8, 69, 0]))
    #expect(drumHit(s) == nil && s.noteTarget(key: 69, velocity: 110) == nil)
    s.send(userSet)
    #expect(drumHit(s) == nil)
    s.send(Wire.select(0, 3, 65))
    #expect(drumHit(s)?.preset == setRoom)
    #expect(s.noteTarget(key: 69, velocity: 110)?.key == 53)
    s.send(userSet)
    #expect(drumHit(s)?.preset == setAnalog)
    s.send(Wire.gs([0x41, 8, 69, 0]) + kitRow(4, 91))
    #expect(drumHit(s) == nil)
    let saved = try s.snapshot()
    s.reset()
    try s.restore(saved)
    #expect(drumHit(s) == nil && s.noteTarget(key: 69, velocity: 110) == nil)
    s.send(Wire.gsReset + userSet)
    #expect(drumHit(s)?.preset == setAnalog)
    s.reset()
    s.send(userSet)
    #expect(s.selection(channel: 9)?.resolution == .retained)
}

@Test func gsUserKitAssignmentAndNoteOffOperateOnInputNotes() throws {
    let s = try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: .sc88Pro))
    s.send(kitSource(8, 60) + kitSource(25, 48, key: 70))
    s.send(kitRow(3, 114) + kitRow(3, 114, key: 70) + kitRow(7, 0) + userSet)
    s.send([0x99, 69, 110])
    _ = s.render(frames: 457)
    s.send([0x89, 69, 0])
    _ = s.render(frames: 3_000)
    #expect(s.activeVoices == 1)
    s.send([0x99, 70, 110])
    _ = s.render(frames: 841)
    #expect(s.activeVoices == 1)
    s.send([0x89, 70, 0])
    _ = s.render(frames: 3_000)
    #expect(s.activeVoices == 0)
}

@Test func gsUserKitSupportsAllNotesAndRejectsInvalidWritesWithoutPartialChanges() throws {
    let bank = try Wire.combined()
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .sc88Pro))
    let name = Wire.gs([0x21, 0x10, 0] + Array("Session Kit ".utf8))
    let off = (0...127).flatMap { kitRow(8, 0, key: UInt8($0), set: 1) }
    s.send(name + off + Wire.select(0, 3, 65, channel: 9))
    for note: UInt8 in 0...127 { #expect(drumHit(s, note) == nil) }
    s.send([0xf6]) // SysEx always cancels a preceding channel status.
    let state = try s.snapshot()
    let broken: [[UInt8]] = [
        [0x21, 0x10, 0, 65], [0x21, 0x10, 0] + [UInt8](repeating: 31, count: 12),
        [0x21, 0x18, 70, 1, 0], [0x21, 0x18, 70, 2], [0x21, 0x17, 0, 0, 127], [0x21, 0x1a, 4, 1, 0],
        [0x21, 0x12, 127, 1, 1], [0x21, 0x1d, 1, 1], [0x21, 0x20, 1, 1]
    ]
    for bad in broken {
        s.send(Wire.gs(bad))
        #expect(try s.snapshot() == state)
    }
    for profile: MIDIProfile in [.gm, .sc55, .xg, .xgLite, .xgLiteExtended, .mt32] {
        let other = try Synthesizer(soundFont: bank, configuration: .init(profile: profile))
        let before = try other.snapshot()
        other.send(name + off)
        #expect(try other.snapshot() == before)
    }
}

@Test func gsUserKitSelectsAnEditedSourceEvenWithoutStandardDrums() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(128, 25, "Analog", high: true)
    ]))
    let s = try Synthesizer(soundFont: bank, configuration: .init(profile: .sc88Pro))
    s.send(kitSource(25, 48) + userSet)
    #expect(drumHit(s)?.preset == setAnalog && drumHit(s)?.key == 48)
    #expect(drumHit(s, 68) == nil)
    s.send([0x99, 69, 110])
    #expect(s.render(frames: 703).contains { $0 != 0 })
}

@Test func gsUserKitPreparesAllSourcePresetsAndPlaysTheSameNotesLive() throws {
    let bank = try Wire.combined(), config = MIDIConfiguration(profile: .sc88Pro)
    let edits = [kitRow(10, 3), kitRow(11, 25), kitRow(12, 48), kitRow(4, 22),
                 kitRow(10, 2, key: 70), kitRow(11, 8, key: 70), kitRow(12, 53, key: 70)]
    let trigger: [UInt8] = [0x99, 69, 110, 70, 110]
    let file = try MIDIFile(events: [
        .init(time: 0, bytes: edits.flatMap { $0 } + userSet),
        .init(time: 0, bytes: trigger)
    ], duration: 0.02)
    let needed = try bank.requiredPresets(for: file, configuration: config)
    #expect(needed.contains(setAnalog) && needed.contains(setRoom))
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    for edit in edits { try #require(live.sendSystemExclusive(edit)) }
    #expect(live.send(0xb9, 0, 0))
    #expect(live.send(0xb9, 32, 3))
    #expect(live.send(0xc9, 64))
    #expect(live.send(0x99, 69, 110))
    #expect(live.send(0x99, 70, 110))
    var actual = [Float](repeating: .nan, count: 2_016)
    actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
    let ref = try Synthesizer(soundFont: bank, configuration: config)
    ref.send(edits.flatMap { $0 } + userSet + trigger)
    #expect(actual.contains { $0 != 0 } && actual == ref.render(frames: 1_008))
    #expect(live.overruns == 0)
}
