// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func pitched(_ low: Int = 60, _ high: Int = 72, _ velocity: Int = 127,
                     _ extra: [Fixture.Generator] = [], wave: Int = 0) -> Fixture.Zone {
    .init(generators: [(43, high * 256 + low), (44, velocity * 256 + 1)] +
          Fixture.base + extra + [(53, wave)])
}

private func extending(_ profile: MIDIProfile = .automatic) -> MIDIConfiguration {
    var config = MIDIConfiguration(profile: profile)
    config.extendMelodicRange = true
    return config
}

@Test func melodicRangeDefaultsToRecordedKeysAndRoundTrips() throws {
    let previous = try JSONDecoder().decode(MIDIConfiguration.self, from: Data("{}".utf8))
    #expect(!previous.extendMelodicRange)
    let legacy = try JSONEncoder().encode(previous)
    #expect(!String(decoding: legacy, as: UTF8.self).contains("extendMelodicRange"))
    let bad = Data(#"{"extendMelodicRange":"yes"}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(MIDIConfiguration.self, from: bad) }
    var config = extending(.sc88Pro)
    config.useGMForMissingVL = true
    let saved = try JSONEncoder().encode(config)
    #expect(try JSONDecoder().decode(MIDIConfiguration.self, from: saved) == config)
    let bank = try Fixture.bank(Fixture.sf2(zones: [pitched()]))
    let s = try Synthesizer(soundFont: bank)
    #expect(s.noteTarget(key: 81, velocity: 100) == nil)
    s.send([0x90, 81, 100])
    #expect(s.activeVoices == 0)
    try s.configure(config)
    s.reset()
    #expect(s.noteTarget(key: 81, velocity: 100)?.key == 72)
    #expect(!bank.hasRegion(at: .init(bank: 0, program: 0), key: 81, velocity: 100))
    #expect(s.select(bank: 0, program: 0))
    #expect(s.noteTarget(key: 81, velocity: 100) == nil)
    s.send([0xc0, 0])
    #expect(s.noteTarget(key: 81, velocity: 100)?.key == 72)
    try s.configure(previous)
    #expect(s.noteTarget(key: 81, velocity: 100) == nil)
}

@Test func melodicRangeUsesOriginalPitchAndEventsOutsideEitherEdge() throws {
    let bank = try Fixture.bank(Fixture.sf2(zones: [pitched()]))
    let full = try Fixture.bank(Fixture.sf2(zones: [pitched(0, 127)]))
    for profile: MIDIProfile in [.gm, .sc88Pro, .xg, .xgLite, .xgLiteExtended] {
        let a = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: extending(profile))
        let b = try Synthesizer(soundFont: full, sampleRate: 44_000, configuration: .init(profile: profile))
        for key: UInt8 in [57, 81, 60, 72, 69] {
            a.reset()
            b.reset()
            #expect(a.noteTarget(key: key, velocity: 100)?.key == max(60, min(72, key)))
            let steps: [[UInt8]] = [
                [0xb0, 91, 0, 93, 0, 0x90, key, 100],
                [0xe0, 48, 80, 0xa0, key, 52, 0xb0, 1, 33],
                [0x80, key, 0]
            ]
            for (i, bytes) in steps.enumerated() {
                a.send(bytes)
                b.send(bytes)
                let notes = a.render(frames: 2_053)
                #expect(notes == b.render(frames: 2_053))
                if i == 0 {
                    #expect(peak(notes) > 0)
                    let hz = 440.0 * exp2((Double(key) - 69) / 12)
                    #expect(abs(frequency(notes) - hz) < 1)
                }
            }
            #expect(a.activeVoices == 0)
        }
    }
}

@Test func melodicRangeKeepsInteriorGapsVelocityAndPartLimits() throws {
    let layers = [pitched(50, 56, 96), pitched(60, 68), pitched(65, 68, 62, wave: 1)]
    let s = try Synthesizer(soundFont: Fixture.bank(Fixture.sf2(zones: layers)), configuration: extending(.xg))
    #expect(s.noteTarget(key: 45, velocity: 96)?.key == 50)
    #expect(s.noteTarget(key: 45, velocity: 97) == nil)
    #expect(s.noteTarget(key: 57, velocity: 80) == nil)
    #expect(s.noteTarget(key: 77, velocity: 62)?.key == 68)
    s.send([0x90, 57, 80, 45, 97])
    #expect(s.activeVoices == 0)
    s.send([0x90, 77, 62])
    #expect(s.activeVoices == 2)
    s.send([0x90, 78, 63])
    #expect(s.activeVoices == 3)
    s.send([0x80, 77, 0])
    _ = s.render(frames: 4_000)
    #expect(s.activeVoices == 1)
    s.send(Wire.xg([8, 0, 0x0f, 46]) + Wire.xg([8, 0, 0x10, 76]))
    #expect(s.noteTarget(key: 45, velocity: 96) == nil)
    #expect(s.noteTarget(key: 46, velocity: 96)?.key == 50)
    #expect(s.noteTarget(key: 76, velocity: 62)?.key == 68)
    #expect(s.noteTarget(key: 77, velocity: 62) == nil)
}

@Test func melodicRangeSkipsSingleKeysAndEdgesWithFixedPitchLayers() throws {
    for zones in [[pitched(60, 60)], [pitched(48, 72, 127, [(46, 59)])],
                  [pitched(), pitched(60, 72, 127, [(56, 0)])], [pitched(52, 80, 127, [(56, 50)])]] {
        let s = try Synthesizer(soundFont: Fixture.bank(Fixture.sf2(zones: zones)), configuration: extending())
        #expect(s.noteTarget(key: 60, velocity: 100) != nil)
        #expect(s.noteTarget(key: 45, velocity: 100) == nil)
        #expect(s.noteTarget(key: 86, velocity: 100) == nil)
    }
    let zones = [pitched(), pitched(71, 72, 127, [(46, 64)])]
    let s = try Synthesizer(soundFont: Fixture.bank(Fixture.sf2(zones: zones)), configuration: extending())
    #expect(s.noteTarget(key: 88, velocity: 100) == nil)
    #expect(s.noteTarget(key: 55, velocity: 100)?.key == 60)
}

@Test func melodicRangeSkipsKitsEffectsAndDedicatedVLButAcceptsGMSubstitution() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Fixture.drum, Wire.patch(0, 120, "Effect"),
        Wire.patch(0, 69, "Oboe"), Wire.patch(64, 0, "Effect"), Wire.patch(33 << 7, 0, "VL")
    ], zones: [pitched()]))
    var config = extending(.xg)
    config.useGMForMissingVL = true
    let s = try Synthesizer(soundFont: bank, configuration: config)
    #expect(s.noteTarget(key: 69, velocity: 80, channel: 9) != nil)
    #expect(s.noteTarget(key: 81, velocity: 80, channel: 9) == nil)
    for pick in [Wire.select(0, 0, 120), Wire.select(33, 0, 0)] {
        s.send(pick)
        #expect(s.noteTarget(key: 69, velocity: 80) != nil)
        #expect(s.noteTarget(key: 81, velocity: 80) == nil)
    }
    s.send(Wire.select(64, 0, 0))
    #expect(s.noteTarget(key: 81, velocity: 80) == nil)
    s.send(Wire.select(33, 0, 119))
    #expect(s.selection()?.target == .init(bank: 0, program: 69))
    #expect(s.noteTarget(key: 91, velocity: 80)?.key == 72)
}

@Test func melodicRangePreservesPortamentoAndReleasesTheInputKey() throws {
    for profile: MIDIProfile in [.xg, .sc88Pro] {
        let bank = try Fixture.bank(Fixture.sf2(zones: [pitched()]))
        let full = try Fixture.bank(Fixture.sf2(zones: [pitched(0, 127)]))
        let a = try Synthesizer(soundFont: bank, sampleRate: 44_000, configuration: extending(profile))
        let b = try Synthesizer(soundFont: full, sampleRate: 44_000, configuration: .init(profile: profile))
        let steps: [[UInt8]] = [[0xb0, 91, 0, 93, 0, 5, 66, 0x90, 69, 95],
                                [0xb0, 84, 69, 0x90, 81, 111, 0x80, 69, 40],
                                [0x80, 72, 0], [0x80, 81, 64]]
        for (i, bytes) in steps.enumerated() {
            a.send(bytes)
            b.send(bytes)
            #expect(a.render(frames: 3_097) == b.render(frames: 3_097))
            #expect(a.activeVoices == (i == 3 ? 0 : 1))
        }
    }
}

@Test func melodicRangePreparedMatchesFileAtArbitraryBlockSizes() throws {
    var zones = Array(repeating: pitched(60, 65), count: 65)
    zones.append(pitched(66, 74, wave: 1))
    let bank = try Fixture.bank(Fixture.sf2(depth: 24, zones: zones))
    let events: [MIDIFile.Event] = [.init(time: 0, bytes: [0x90, 82, 100], port: 0)]
    let file = try MIDIFile(events: events, duration: 0.2)
    let config = extending(.gm)
    let ready = try bank.preparing(for: file, configuration: config)
    let reference = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    #expect(reference.noteTarget(key: 82, velocity: 100)?.key == 74)
    reference.send(events[0].bytes)
    #expect(reference.activeVoices == 1)
    #expect(live.send(0x90, 82, 100))
    for frames in [1, 31, 64, 91, 1_053] {
        var out = [Float](repeating: .nan, count: 2 * frames)
        out.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(out == reference.render(frames: frames))
        if frames > 64 { #expect(peak(out) > 0) }
    }
    #expect(live.overruns == 0)
}
