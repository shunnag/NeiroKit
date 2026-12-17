// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

extension Wire {
    static func mt(_ addressAndData: [UInt8], id: UInt8 = 0x10) -> [UInt8] {
        var packet = gs(addressAndData, id: id)
        packet[3] = 0x16
        return packet
    }
    static let mtReset = mt([0x7f, 0, 0, 0])
}

private func mtSynth(_ extra: [Fixture.Patch] = [], profile: MIDIProfile = .mt32,
                     device: UInt8 = 0) throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.high, Fixture.drum] + extra))
    return try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: 128,
                           configuration: .init(profile: profile, deviceNumber: device))
}

@Test func mt32PowerOnAndBank127Priority() throws {
    let melodic = (0..<128).map { Wire.patch(127, $0, "LA \($0)") }
    let s = try mtSynth(melodic + [Wire.patch(128, 127, "CM kit")])
    let initial: [UInt8] = [68, 48, 95, 78, 41, 3, 110, 122]
    for port in MIDIPort.allCases {
        for ch: UInt8 in 0..<16 {
            let pick = try #require(s.selection(channel: ch, port: port))
            #expect(pick.map == .mt32)
            if (1...8).contains(ch) {
                #expect(pick.program == initial[Int(ch) - 1])
                #expect(pick.target == .init(bank: 127, program: UInt16(pick.program)))
            } else if ch == 9 {
                #expect(pick.kind == .drum)
                #expect(pick.target == .init(bank: 128, program: 127))
            } else {
                #expect(pick.resolution == .silent && pick.target == nil)
            }
            s.send([0x90 | ch, 60, 127], port: port)
        }
        #expect(s.activeVoices == (port == .a ? 9 : 18))
        for pc: UInt8 in 0..<128 {
            s.send(Wire.select(8, 127, pc, channel: 1), port: port)
            let pick = try #require(s.selection(channel: 1, port: port))
            #expect(pick.target == .init(bank: 127, program: UInt16(pc)))
            #expect(pick.resolution == .exact && pick.msb == 0 && pick.lsb == 0)
        }
        s.send([0xc9, 52], port: port)
        #expect(s.selection(channel: 9, port: port)?.program == 0)
    }
}

@Test func mt32GMSubstitutesAndRules() throws {
    let s = try mtSynth([Wire.patch(0, 36, "Bass"), Wire.patch(0, 48, "Strings"), Wire.patch(0, 55, "Hit")])
    #expect(s.selection(channel: 1)?.target?.program == 36)
    #expect(s.selection(channel: 2)?.target?.program == 48)
    #expect(s.selection(channel: 8)?.target?.program == 55)
    #expect(s.selection(channel: 1)?.resolution == .fallback)
    #expect(s.selection(channel: 1)?.reason == .missingPreset)
    let config = MIDIConfiguration(profile: .mt32, mappings: [
        .init(map: .mt32, kind: .melodic, program: 68, target: .init(bank: 0, program: 1)),
        .init(map: .mt32, kind: .drum, program: 0, target: nil)
    ])
    let decoded = try JSONDecoder().decode(MIDIConfiguration.self, from: JSONEncoder().encode(config))
    try s.configure(decoded)
    #expect(s.selection(channel: 1)?.target?.program == 1)
    #expect(s.selection(channel: 1)?.resolution == .rule)
    s.send([0x99, 60, 127])
    #expect(s.activeVoices == 0)
    for kind in [MIDIToneKind.drum, .melodic, .sfx] {
        let invalid = MIDIMapping(map: .mt32, kind: kind, variation: kind == .melodic ? 1 : 0,
                                  program: 1, target: nil)
        #expect(throws: NeiroError.self) { try s.configure(.init(profile: .mt32, mappings: [invalid])) }
        #expect(s.selection(channel: 1)?.target?.program == 1)
    }
}

@Test func mt32PitchBendAndRPN() throws {
    let s = try mtSynth()
    s.send(Wire.mt([0x10, 0, 3, 0]))
    s.send([0xc1, 0, 0xe1, 127, 127, 0x91, 69, 127])
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 1)
    s.send([0xb1, 101, 0, 100, 0, 6, 24])
    #expect(abs(frequency(s.render(frames: 4400)) - 1760) < 1)
    s.send([0xb1, 6, 25, 0xe1, 0, 0])
    #expect(abs(frequency(s.render(frames: 4400)) - 110) < 1)
    s.send([0xb1, 121, 0])
    #expect(abs(frequency(s.render(frames: 4400)) - 440) < 1)
}

@Test func mt32RhythmHolesEffectsAndReleaseUseTheirOriginalKeys() throws {
    let native = try mtSynth([Wire.patch(128, 127, "Native")])
    let gs = try mtSynth([Wire.patch(128, 56, "Effects")])
    let gm = try mtSynth()
    for n: UInt8 in 0..<128 {
        let normal = (35...51).contains(n) || [54, 56, 75].contains(n) || (60...73).contains(n)
        let effect = (76...108).contains(n)
        for s in [native, gs, gm] {
            let shouldPlay = normal || (effect && s !== gm)
            let count = s.activeVoices
            s.send([0x99, n, 120])
            #expect(s.activeVoices == count + (shouldPlay ? 1 : 0))
        }
    }
    #expect(native.activeVoices == 67)
    #expect(gs.activeVoices == 67)
    #expect(gm.activeVoices == 34)
    for s in [native, gs] {
        s.reset()
        s.send(Wire.mt([0x10, 0, 3, 0]))
        s.send([0x99, 93, 127])
        #expect(abs(frequency(s.render(frames: 4400)) - (s === gs ? 440 : 1760)) < 1)
        s.send([0x89, 93, 0])
        _ = s.render(frames: 900)
        #expect(s.activeVoices == 0)
    }
    gm.reset()
    gm.send(Wire.mt([0x10, 0, 3, 0]))
    gm.send([0x99, 44, 110])
    #expect(abs(frequency(gm.render(frames: 4400)) - 116.54) < 0.5)
    gm.send([0x89, 44, 0])
    gm.advance(frames: 900)
    #expect(gm.activeVoices == 0)
}

@Test func mt32AssignmentIsAtomicAndPortLocal() throws {
    let s = try mtSynth()
    s.send([0x91, 60, 100, 0xb1, 64, 127, 0x81, 60, 0])
    s.send(Wire.mt([0x10, 0, 0x0d, 0, 17]))
    s.send([0x90, 62, 100])
    #expect(s.activeVoices == 1)
    s.send(Wire.mt([0x10, 0, 0x0d, 0, 0, 16, 16, 16, 16, 16, 16, 15]))
    s.advance(frames: 1000)
    #expect(s.activeVoices == 0)
    s.send([0x91, 60, 100, 0x99, 60, 100, 0x93, 69, 100])
    #expect(s.activeVoices == 0)
    s.send([0xc0, 7, 0x90, 60, 100])
    #expect(s.selection(channel: 1)?.program == 7 && s.selection(channel: 2)?.program == 7)
    #expect(s.activeVoices == 2)
    s.send([0x9f, 60, 100])
    #expect(s.activeVoices == 3)
    s.send([0x90, 60, 100, 0x91, 60, 100], port: .b)
    #expect(s.activeVoices == 4)
    #expect(s.selection(channel: 1, port: .b)?.program == 68)
    s.send(Wire.mtReset)
    #expect(s.activeVoices == 0)
    s.send([0x90, 60, 100, 0x9f, 60, 100])
    #expect(s.activeVoices == 0)
    s.send([0x91, 60, 100, 0x99, 60, 100])
    #expect(s.activeVoices == 2)
}

@Test func mt32SystemWritesRejectBadChecksumsAndIgnoreTimbres() throws {
    let s = try mtSynth(profile: .automatic, device: 3)
    let packet = Wire.mt([0x10, 0, 0x16, 0], id: 0x13)
    var invalid = packet
    invalid[invalid.count - 2] ^= 1
    for message in [invalid, Wire.mtReset, Wire.mt([0x10, 0, 0x16, 101], id: 0x13),
                    Wire.mt([0x10, 0, 0x16, 0, 0], id: 0x13),
                    Wire.mt([8, 0, 0] + Array(repeating: 32, count: 246), id: 0x13)] {
        s.send(message)
        #expect(s.selection()?.map == .automatic)
    }
    s.send(Array(packet.prefix(6)))
    s.send(0xf8)
    s.send(Array(packet.dropFirst(6)))
    #expect(s.selection(channel: 1)?.map == .mt32)
    s.send([0x91, 69, 127])
    #expect(s.activeVoices == 1 && peak(s.render(frames: 512)) == 0)
    s.send(Wire.mt([0x10, 0, 0x16, 50], id: 0x13))
    let half = peak(s.render(frames: 500))
    s.send(Wire.mt([0x10, 0, 0x16, 100], id: 0x13))
    let full = peak(s.render(frames: 250))
    #expect(abs(half * 2 - full) < 0.0001 && full > 0.01)
    s.send(Wire.mt([8, 0, 0, 0, 127, 1], id: 0x13))
    #expect(s.selection(channel: 1)?.program == 68 && s.activeVoices == 1)
    s.send(Wire.mt([0x7f, 0, 0, 0], id: 0x13))
    #expect(s.activeVoices == 0)
}

@Test func mt32AutomaticResetAfterOtherSongs() throws {
    let s = try mtSynth([Wire.patch(127, 68, "LA")], profile: .automatic)
    let songs: [([UInt8], MIDIProfile)] = [(Wire.gm, .gm), (Wire.gsReset, .sc88Pro), (Wire.xgOn, .xg)]
    var invalid = Wire.mtReset
    invalid[invalid.count - 2] ^= 1
    for (start, map) in songs {
        s.send(start + [0x90, 69, 100])
        s.send(Wire.mt([0x10, 0, 0x16, 0]) + invalid)
        #expect(s.selection()?.map == map && s.activeVoices == 1)
        s.send(Wire.mtReset, port: .b)
        #expect(s.activeVoices == 0)
        let pick = try #require(s.selection(channel: 1))
        #expect(pick.map == .mt32 && pick.target?.bank == 127 && pick.target?.program == 68)
        s.send([0x90, 69, 100])
        #expect(s.activeVoices == 0)
        s.send([0x91, 69, 100], port: .b)
        #expect(s.activeVoices == 1)
    }
}

@Test func mt32AutomaticResetRespectsDualModulesAndExplicitProfiles() throws {
    let auto = try mtSynth(profile: .automatic)
    auto.send(Wire.gs([0, 0, 127, 1]))
    auto.send([0x90, 60, 110])
    auto.send([0x90, 64, 90], port: .b)
    auto.send(Wire.mtReset, port: .b)
    #expect(auto.activeVoices == 1)
    #expect(auto.selection()?.map == .sc88Pro)
    #expect(auto.selection(channel: 1, port: .b)?.map == .mt32)
    for profile: MIDIProfile in [.gm, .sc55, .sc55Map, .sc88, .sc88Pro, .xg] {
        let s = try mtSynth(profile: profile)
        s.send([0x90, 60, 110])
        s.send(Wire.mtReset)
        #expect(s.selection()?.map == profile && s.activeVoices == 1)
    }
}

@Test func mt32ReverbControlsAndProfileTransitions() throws {
    let s = try mtSynth()
    func tail(_ mode: UInt8, _ time: UInt8, _ level: UInt8) -> [Float] {
        s.reset()
        s.send(Wire.mt([0x10, 0, 1, mode, time]))
        s.send(Wire.mt([0x10, 0, 3, level]))
        s.send([0x91, 69, 127])
        _ = s.render(frames: 500)
        s.send([0x81, 69, 0])
        _ = s.render(frames: 800)
        return s.render(frames: 15_000)
    }
    let room = tail(0, 2, 7)
    #expect(peak(room) > 0)
    #expect(peak(tail(0, 2, 0)) == 0)
    #expect(room != tail(0, 6, 7))
    #expect(room != tail(1, 2, 7))
    #expect(room != tail(2, 2, 7))
    let tap = tail(3, 4, 7)
    #expect(peak(Array(tap.prefix(4000))) == 0 && peak(tap) > 0)
    s.send(Wire.gsReset)
    #expect(s.selection()?.map == .sc88Pro)
    s.send(Wire.mtReset)
    #expect(s.selection(channel: 1)?.map == .mt32)
    s.send(Wire.xgOn)
    #expect(s.selection()?.map == .xg)
    s.send(Wire.mt([0x10, 0, 0x16, 0]))
    #expect(s.selection()?.map == .xg)
    s.send(Wire.gm)
    #expect(s.selection()?.map == .gm)
    s.send(0xff)
    #expect(s.selection(channel: 1)?.map == .mt32)
}
