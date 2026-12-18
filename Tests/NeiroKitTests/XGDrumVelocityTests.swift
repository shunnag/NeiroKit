// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func sense(_ pitch: UInt8, _ filter: UInt8 = 64, key: UInt8 = 69, setup: UInt8 = 0) -> [UInt8] {
    Wire.xg([0x30 + setup, key, 0x60, pitch]) + Wire.xg([0x30 + setup, key, 0x61, filter])
}

private func hit(_ velocity: UInt8, _ key: UInt8 = 69, _ part: UInt8 = 9) -> [UInt8] {
    [0xb0 + part, 91, 0, 93, 0, 94, 0, 0x90 + part, key, velocity]
}

@Test func xgDrumVelocityPitchUsesPartVelocityBeforeSF2Overrides() throws {
    let zone = Fixture.Zone(generators: Array(Fixture.base.dropLast()) + [(47, 88), (53, 0), (54, 1)])
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    func play(_ depth: UInt8, _ velocity: UInt8, edit: [UInt8] = []) -> [Float] {
        s.send(Wire.xgOn + sense(depth) + edit + hit(velocity))
        return s.render(frames: 8192)
    }
    let plain = play(64, 20)
    #expect(plain == play(64, 127))
    for d: UInt8 in [48, 49, 56, 63, 64, 65, 72, 79, 80] {
        for v: UInt8 in [1, 32, 64, 100, 127] {
            let expected = 440 * exp2(Double(Int(d) - 64) / 16 * Double(v) / 127 / 12)
            #expect(abs(frequency(play(d, v)) - expected) < 0.2)
        }
    }
    #expect(play(80, 32) == play(80, 64, edit: Wire.xg([8, 9, 0x0c, 32])))
    #expect(play(48, 96) == play(48, 64, edit: Wire.xg([8, 9, 0x0d, 80])))
}

@Test func xgDrumVelocityCutoffTracksKeyAndSetupAcrossReset() throws {
    let zone = Fixture.Zone(generators: [(8, 7200)] + Fixture.base + [(53, 0)])
    let s = try Fixture.synth(Fixture.sf2(zones: [zone]))
    func render(_ settings: [UInt8], _ part: UInt8 = 9) -> [Float] {
        s.send(Wire.xgOn + settings + hit(127, 81, part))
        return s.render(frames: 4096)
    }
    let dry = render([])
    let edit = sense(64, 80, key: 81)
    let bright = render(edit)
    let dark = render(sense(64, 48, key: 81))
    #expect(peak(bright) > peak(dry) * 1.5)
    #expect(peak(dry) > peak(dark) * 3)
    #expect(render(sense(64, 80, key: 80)) == dry)
    #expect(render(sense(64, 80, key: 81, setup: 1)) == dry)
    #expect(render(edit + Wire.xg([8, 2, 7, 2]), 2) == bright)
    #expect(render(edit + Wire.xg([8, 2, 7, 1]), 2) == dry)
    #expect(render(edit + Wire.xg([0, 0, 0x7d, 1])) == bright)
    #expect(render(edit + Wire.xg([0, 0, 0x7d, 0])) == dry)
}

@Test func xgDrumVelocityUpdatesHeldNotesAndSurvivesPitchOnlyChanges() throws {
    let s = try Fixture.synth()
    func track(_ chunks: [Int]) -> [Float] {
        s.send(Wire.xgOn + hit(127))
        _ = s.render(frames: 259)
        s.send(sense(80))
        var data: [Float] = []
        for n in chunks { data += s.render(frames: n) }
        #expect(abs(frequency(data) - 466.164) < 0.3)
        s.send([0xe9, 0, 32])
        for n in chunks { data += s.render(frames: n) }
        #expect(abs(frequency(Array(data.suffix(data.count / 2))) - 440) < 0.3)
        return data
    }
    let audio = track([4096])
    #expect(track([1, 63, 512, 341, 3179]) == audio)
}

@Test func xgDrumVelocityRejectsBadValuesUnassignedNotesAndOtherProfiles() throws {
    for profile: MIDIProfile in [.gm, .sc88Pro, .xg, .xgLite, .xgLiteExtended] {
        let s = try Synthesizer(soundFont: Fixture.bank(Fixture.sf2()), sampleRate: 44_000,
                                configuration: .init(profile: profile))
        let original = try s.snapshot()
        s.send(sense(47, 81) + sense(127, 0) + sense(80, 80, key: 12) + sense(80, 80, key: 92))
        s.send(sense(48, 48, setup: 4))
        #expect(try s.snapshot() == original)
        s.send(sense(80, 48))
        let changed = try s.snapshot() != original
        #expect(changed == (profile == .xg))
    }
}
