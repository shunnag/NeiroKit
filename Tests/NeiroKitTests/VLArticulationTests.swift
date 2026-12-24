// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let flute = Wire.select(97, 113, 73)
private let a4: [UInt8] = [0x90, 69, 127]
private let dry: [UInt8] = [0xb0, 91, 0, 93, 0]

private func edits(_ number: UInt8, _ depth: UInt8 = 127, address: UInt8 = 3, part: UInt8 = 0) -> [UInt8] {
    Wire.xg([9, part, address, number]) + Wire.xg([9, part, address + 1, depth])
}

private func vlBank(_ forced: Bool = false) throws -> SoundFont {
    let zone = Fixture.Zone(generators: Fixture.base + (forced ? [(47, 127)] : []) + [(53, 0)])
    return try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Fixture.drum, Wire.patch(0, 73, "Flute")],
                                       zones: [zone]))
}

private func vlPlayer(_ bank: SoundFont, _ profile: MIDIProfile = .xg, limit: Int = 8) throws -> Synthesizer {
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: limit,
                            configuration: .init(profile: profile))
    s.send(dry)
    return s
}

@Test func vlPressureReceivesBeforeSelectionAndResetsTheBoardDefaults() throws {
    let bank = try vlBank()
    for cc: UInt8 in [2, 4] {
        let s = try vlPlayer(bank)
        s.send(edits(cc) + flute + a4)
        #expect(s.selection()?.kind == .vl)
        let open = peak(s.render(frames: 2_048))
        #expect(open > 0.05)
        s.send([0xb0, cc, 0])
        let ramp = s.render(frames: 64)
        #expect(peak(ramp) > 0)
        #expect(peak(s.render(frames: 1_024)) == 0)
        s.send([0xb0, 121, 0])
        _ = s.render(frames: 512)
        #expect(abs(peak(s.render(frames: 2_048)) - open) < 0.002)
        s.send(edits(cc, 0))
        _ = s.render(frames: 64)
        #expect(peak(s.render(frames: 512)) == 0)
        s.send([0xb0, cc, 0])
        _ = s.render(frames: 512)
        #expect(abs(peak(s.render(frames: 2_048)) - open) < 0.002)
    }
}

@Test func vlPressureUsesPartVelocityAndChannelPressureIndependently() throws {
    let bank = try vlBank(true)
    func at(_ source: UInt8, _ velocity: UInt8, _ pressure: UInt8) throws -> Float {
        let s = try vlPlayer(bank)
        s.send(flute + edits(source) + [0xd0, pressure, 0x90, 69, velocity])
        return peak(s.render(frames: 2_048))
    }
    let full = try at(97, 127, 0)
    #expect(full > 0.05)
    #expect(try at(97, 32, 127) < 0.3 * full)
    #expect(try at(96, 127, 0) == 0)
    #expect(try at(96, 32, 127) == full)
    #expect(try at(0, 1, 0) == full)
    #expect(try at(32, 1, 0) == full)
}

@Test func vlEmbouchureHasANeutralCenterAndTracksLiveControls() throws {
    let bank = try vlBank()
    for cc: UInt8 in [5, 13, 65, 84, 98] {
        let s = try vlPlayer(bank)
        s.send(flute + edits(cc, address: 5))
        if cc == 98 { s.send([0xb0, 101, 0, 100, 0, 6, 0]) }
        else if cc != 13 { s.send([0xb0, cc, 64]) }
        s.send(a4)
        #expect(abs(frequency(s.render(frames: 4_096)) - 440) < 1)
        s.send(cc == 98 ? [0xe0, 127, 127] : [0xb0, cc, 127])
        #expect(abs(frequency(s.render(frames: 4_096)) - 466.16) < 1)
        s.send(cc == 98 ? [0xe0, 0, 0] : [0xb0, cc, 0])
        #expect(abs(frequency(s.render(frames: 4_096)) - 415.30) < 1)
        s.send(edits(cc, 0, address: 5))
        #expect(abs(frequency(s.render(frames: 4_096)) - 466.16) < 1)
    }
}

@Test func vlArticulationStaysOnTheSelectedPartAndItsOriginalVoices() throws {
    let bank = try vlBank()
    let s = try vlPlayer(bank)
    s.send([0xb0, 2, 0] + edits(2, part: 1) + flute + a4)
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send(Wire.select(0, 0, 73) + edits(2))
    _ = s.render(frames: 64)
    #expect(peak(s.render(frames: 512)) == 0)
    s.send(a4)
    #expect(peak(s.render(frames: 512)) > 0.01)
    let clean = try vlPlayer(bank)
    clean.send(Wire.select(0, 0, 73) + a4)
    _ = clean.render(frames: 512)
    #expect(clean.render(frames: 512) == s.render(frames: 512))
}

@Test func vlArticulationIgnoresOtherModesAndMalformedWrites() throws {
    let bank = try vlBank()
    for profile: MIDIProfile in [.xg, .gm, .sc88Pro, .xgLite, .xgLiteExtended] {
        let s = try vlPlayer(bank, profile)
        s.send(0xf7) // Clear running status before comparing the parser image.
        let base = try s.snapshot()
        for data: [UInt8] in [[9, 0, 3, 99], [9, 0, 3, 2, 0], [9, 16, 3, 2], [9, 0, 23, 0]] {
            s.send(Wire.xg(data))
        }
        s.send(Wire.xg([9, 0, 4, 127], id: 0x11))
        if profile != .xg { s.send(edits(2) + edits(13, address: 5)) }
        #expect(try s.snapshot() == base)
    }
}

@Test func vlTonguingStaysIndependentOfRPNDataEntry() throws {
    let bank = try vlBank()
    let select: [UInt8] = [0xb0, 101, 0, 100, 0, 6, 12]
    let clear: [UInt8] = [0xb0, 101, 127, 100, 127]
    let wheel: [UInt8] = [0xe0, 127, 127]
    let cases: [(UInt8, [UInt8])] = [(96, []), (127, []), (127, [38, 99])]
    for (depth, lsb) in cases {
        let a = try vlPlayer(bank)
        let b = try vlPlayer(bank)
        let setup = flute + edits(22, depth, address: 7) + select
        // CC22 is the assigned VL controller. CC38 is the data LSB,
        // ignored for XG bend range. Neither writes the data MSB.
        a.send(setup + [0xb0, 22, 127] + lsb + clear)
        b.send(setup + clear + [0xb0, 22, 127])
        a.send(wheel + a4)
        b.send(wheel + a4)
        let open = a.render(frames: 4_096)
        #expect(open == b.render(frames: 4_096))
        #expect(abs(frequency(open) - 880) < 1)
        a.send([0xb0, 22, 0])
        _ = a.render(frames: 128)
        let closed = peak(a.render(frames: 2_048))
        #expect(closed > 0 && closed < peak(open) * 0.75)
        a.send([0xb0, 22, 127])
        _ = a.render(frames: 128)
        let restored = a.render(frames: 4_096)
        #expect(peak(restored) > closed)
        #expect(abs(frequency(restored) - 880) < 1)
    }
}

@Test func vlTimbreRespondsIndividuallyAndDoesNotGenerateSoundInSilence() throws {
    let bank = try vlBank()
    func output(_ route: [UInt8]) throws -> [Float] {
        let s = try vlPlayer(bank)
        s.send(flute + route + [0xb0, 12, 84] + a4)
        let data = s.render(frames: 2_600)
        s.send([0x80, 69, 64])
        _ = s.render(frames: 1_024)
        #expect(s.activeVoices == 0)
        #expect(peak(s.render(frames: 256)) == 0)
        return data
    }
    let base = try output([])
    for address: UInt8 in stride(from: 3, through: 21, by: 2) {
        let wet = try output(edits(12, address: address))
        #expect(wet.allSatisfy { $0.isFinite })
        #expect(peak(wet) > 0.001)
        #expect(!wet.elementsEqual(base))
        #expect(try output(edits(12, 64, address: address)) == base)
        let fixed = try output(edits(0, 0, address: address))
        #expect(fixed.elementsEqual(base) == !(9...15).contains(address))
    }
}

@Test func vlEffectsPreserveChunkBoundariesAndClearOnSteal() throws {
    let bank = try vlBank()
    let prepared = try bank.preparing([.init(bank: 0, program: 73)])
    var settings = [UInt8]()
    for address: UInt8 in stride(from: 3, through: 21, by: 2) {
        settings += edits(2, 103, address: address)
    }
    func output(_ font: SoundFont, _ block: Int) throws -> [Float] {
        let s = try vlPlayer(font, limit: 1)
        s.send(settings + flute + a4)
        var result = [Float]()
        for value: UInt8 in [31, 67, 100, 127, 8, 53, 116] {
            s.send([0xb0, 2, value])
            for frame in stride(from: 0, to: 327, by: block) {
                result += s.render(frames: min(block, 327 - frame))
            }
        }
        // A non-VL selection can immediately reuse the same slot.
        s.send(Wire.select(0, 0, 73) + a4)
        let clean = try vlPlayer(font)
        clean.send(Wire.select(0, 0, 73) + a4)
        #expect(s.render(frames: 1_024) == clean.render(frames: 1_024))
        s.reset()
        s.send(dry + settings + flute + a4)
        s.send([0xb0, 2, 31])
        #expect(s.render(frames: 327).elementsEqual(result.prefix(654)))
        return result
    }
    let expected = try output(bank, 7)
    #expect(peak(expected) > 0.001)
    for block in [1, 31, 64, 512] {
        #expect(try output(prepared, block) == expected)
    }
}

@Test func vlLiveControllerTimingMatchesTheFilePath() throws {
    let raw = try vlBank()
    let ready = try raw.preparing([.init(bank: 0, program: 73)])
    let ref = try vlPlayer(raw)
    let live = try LiveInstrument(prepared: ready, sampleRate: 44_000, configuration: .init(profile: .xg))
    for data in [edits(2), edits(13, address: 5), edits(2, address: 11), edits(96, address: 13)] {
        ref.send(data)
        for cursor in [0, 9] {
            #expect(live.sendSystemExclusive(Array(data[cursor..<(cursor + 9)])))
        }
    }
    #expect(live.send(0xb0, 91, 0))
    #expect(live.send(0xb0, 93, 0))
    #expect(live.send(0xb0, 0, 97))
    #expect(live.send(0xb0, 32, 113))
    #expect(live.send(0xc0, 73))
    #expect(live.send(0x90, 69, 127))
    ref.send(flute + a4)
    for v: UInt8 in [73, 127, 23, 78, 0, 9, 117] {
        for data: [UInt8] in [[0xb0, 2, v], [0xb0, 13, 127 - v], [0xd0, v]] {
            ref.send(data)
            #expect(live.send(data[0], data[1], data.count == 3 ? data[2] : 0))
        }
        let expected = ref.render(frames: 173)
        var actual = [Float](repeating: .nan, count: 346)
        actual.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(actual == expected)
    }
    #expect(live.overruns == 0)
}

// A VL system edit (model 57h) is distinct from XG multipart
// edits on model 4Ch, even where the three address bytes match.
private func native(_ address: UInt8, _ value: UInt8, id: UInt8 = 0x10) -> [UInt8] {
    [0xf0, 0x43, id, 0x57, 0, 0, address, value, 0xf7]
}

@Test func vlBreathRespondsToExplicitControllerAssignmentsOnly() throws {
    let bank = try vlBank()
    func play(_ mode: UInt8, _ control: UInt8, _ expr: UInt8, _ curve: UInt8 = 64) throws -> Float {
        let s = try vlPlayer(bank)
        s.send(native(11, mode) + native(12, curve) + edits(2))
        s.send([0xb0, 2, control, 11, expr] + flute + a4)
        return peak(s.render(frames: 1024))
    }
    let medium = try play(0, 64, 127)
    #expect(medium > 0.01)
    #expect(try play(0, 64, 127, 48) > 1.4 * medium)
    #expect(try play(0, 64, 127, 80) < 0.6 * medium)
    #expect(try play(0, 0, 127) == 0)
    let full = try play(0, 127, 127)
    #expect(try play(1, 0, 127) == full)
    #expect(try play(1, 127, 0) == 0)
    let s = try vlPlayer(bank), reference = try vlPlayer(bank)
    for player in [s, reference] {
        player.send(flute + [0xb0, 2, 0] + a4)
        _ = player.render(frames: 173)
    }
    s.send(native(11, 1) + native(12, 48) + native(16, 1))
    #expect(s.render(frames: 1_024) == reference.render(frames: 1_024))
}

@Test func vlBreathVelocityUsesIncomingTouchAndIndependentDepth() throws {
    let bank = try vlBank(true)
    let s = try vlPlayer(bank)
    s.send(flute + edits(2) + native(16, 1) + native(17, 64) + native(18, 64))
    s.send([0xb0, 2, 0, 0x90, 69, 32])
    let quiet = peak(s.render(frames: 2_048))
    #expect(quiet > 0)
    s.send([0xb0, 2, 127, 0xd0, 127])
    #expect(abs(peak(s.render(frames: 1_024)) - quiet) < 0.001)
    s.send(native(17, 0) + native(18, 127))
    _ = s.render(frames: 64)
    #expect(peak(s.render(frames: 1_024)) > quiet * 3.8)
    s.send(native(18, 0))
    _ = s.render(frames: 64)
    #expect(peak(s.render(frames: 1_024)) == 0)
}

private let touchSettings: [UInt8] = [
    (16, 2), (17, 0), (18, 127), (19, 0),
    (20, 0), (21, 0), (22, 0), (23, 127)
].flatMap { (x: (UInt8, UInt8)) in native(x.0, x.1) }

@Test func vlTouchFadesFromVelocityToChannelAftertouchOnTheVoiceClock() throws {
    let bank = try vlBank()
    let s = try vlPlayer(bank)
    s.send(touchSettings + flute + edits(2) + a4)
    let loud = peak(s.render(frames: 300))
    #expect(loud > 0.02)
    _ = s.render(frames: 700)
    #expect(peak(s.render(frames: 512)) == 0)
    s.send([0xd0, 64])
    let medium = peak(s.render(frames: 512))
    #expect(medium > 0.01 && medium < loud)
    s.send([0xd0, 127])
    #expect(peak(s.render(frames: 512)) > 1.9 * medium)
    s.send([0xd0, 0])
    _ = s.render(frames: 64)
    #expect(peak(s.render(frames: 512)) == 0)
    let slow = try vlPlayer(bank)
    slow.send(touchSettings + native(19, 64) + flute + edits(2) + a4)
    slow.advance(frames: 1_024)
    #expect(peak(slow.render(frames: 512)) > loud * 0.75)
    slow.advance(frames: 15_000)
    #expect(peak(slow.render(frames: 512)) == 0)
}

@Test func vlWXExpandsTheLipRangeForHeldVLVoicesAndTheirAssignedWheel() throws {
    let bank = try vlBank()
    func rendered(_ select: [UInt8], _ edits: [UInt8], _ expanded: Bool, _ bend: UInt8) throws -> [Float] {
        let s = try vlPlayer(bank)
        s.send(select + edits + a4)
        _ = s.render(frames: 256)
        s.send(native(15, expanded ? 1 : 0) + [0xe0, 0, bend])
        return s.render(frames: 4_096)
    }
    for setup in [[UInt8](), Wire.xg([8, 0, 0x70, 52]), edits(98, address: 5)] {
        let down = try rendered(flute, setup, false, 0)
        #expect(try rendered(flute, setup, true, 48) == down)
        let middle = try rendered(flute, setup, false, 64)
        #expect(try rendered(flute, setup, true, 64) == middle)
        let top = try rendered(flute, setup, true, 96)
        #expect(try rendered(flute, setup, true, 127) == top)
        #expect(frequency(top) > 490)
    }
    let standard = Wire.select(0, 0, 73)
    let unedited = try rendered(standard, [], false, 48)
    #expect(try rendered(standard, [], true, 48) == unedited)
}

@Test func vlLocksSeparateSystemOnFromAllParameterReset() throws {
    let s = try vlPlayer(vlBank())
    func test(_ lip: UInt8, _ breath: UInt8) throws -> (Float, Double) {
        s.reset()
        s.send(native(13, lip) + native(14, breath) + native(11, 1) + native(15, 1))
        s.send(Wire.xgOn + dry + flute + edits(2))
        s.send([0xb0, 2, 0, 0xe0, 0, 48] + a4)
        let samples = s.render(frames: 4096)
        s.send(Wire.xg([0, 0, 0x7f, 0]) + dry + flute + edits(2) + [0xb0, 2, 0] + a4)
        #expect(peak(s.render(frames: 1_024)) == 0)
        return (peak(samples), frequency(samples))
    }
    #expect(try test(1, 0).0 == 0)
    let held = try test(1, 1)
    #expect(held.0 > 0.01 && abs(held.1 - 392) < 1)
    let normal = try test(0, 1)
    #expect(normal.0 > 0.01 && abs(normal.1 - 427.47) < 1)
}

@Test func vlNativeOnlyRespondsToValidAddressedParametersInFullXG() throws {
    let bank = try vlBank()
    for mode: MIDIProfile in [.xg, .automatic, .gm, .xgLite, .xgLiteExtended, .sc88Pro] {
        let s = try vlPlayer(bank, mode)
        s.send(0xf7)
        let clean = try s.snapshot()
        for (a, v): (UInt8, UInt8) in [
            (10, 1), (11, 2), (12, 47), (12, 81), (13, 2), (14, 2), (15, 2), (16, 3), (24, 1)
        ] {
            s.send(native(a, v))
        }
        for i in UInt8(11)...23 {
            s.send(native(i, 1, id: 0x11))
            s.send(Wire.xg([0, 0, i, 1]))
            s.send([0xf0, 0x43, 0x10, 0x57, 0, 1, i, 1, 0xf7])
            s.send([0xf0, 0x43, 0x10, 0x57, 0, 0, i, 1, 0, 0xf7])
            if mode != .xg { s.send(native(i, 1)) }
        }
        #expect(try s.snapshot() == clean)
    }
}

@Test func vlTouchPitchFilterAndLevelAreIndependentOfRenderBlockSize() throws {
    let bank = try vlBank()
    let ready = try bank.preparing([.init(bank: 0, program: 73)])
    let routes = edits(2) + edits(2, address: 5) + edits(2, address: 11)
    let changes = touchSettings + native(19, 42) + routes
    func play(_ block: Int) throws -> [Float] {
        let s = try vlPlayer(bank)
        s.send(changes + flute + [0xb0, 1, 60] + a4)
        var result = [Float]()
        for value: UInt8 in [64, 32, 96, 0, 127] {
            s.send([0xd0, value])
            for i in stride(from: 0, to: 1_337, by: block) {
                result += s.render(frames: min(block, 1_337 - i))
            }
        }
        return result
    }
    let expected = try play(1)
    #expect(peak(expected) > 0.005)
    for block in [31, 64, 512] {
        let output = try play(block)
        #expect(output.elementsEqual(expected))
    }
    let live = try LiveInstrument(prepared: ready, sampleRate: 44_000, configuration: .init(profile: .xg))
    for cursor in stride(from: 0, to: changes.count, by: 9) {
        #expect(live.sendSystemExclusive(Array(changes[cursor..<(cursor + 9)])))
    }
    for b: (UInt8, UInt8, UInt8) in [
        (0xb0, 91, 0), (0xb0, 93, 0), (0xb0, 0, 97), (0xb0, 32, 113),
        (0xc0, 73, 0), (0xb0, 1, 60), (0x90, 69, 127)
    ] {
        #expect(live.send(b.0, b.1, b.2))
    }
    for (i, value) in [UInt8(64), 32, 96, 0, 127].enumerated() {
        #expect(live.send(0xd0, value))
        var result = [Float](repeating: .nan, count: 2_674)
        result.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(result.elementsEqual(expected[(i * 2_674)..<((i + 1) * 2_674)]))
    }
    #expect(live.overruns == 0)
}

// With only a volume LFO in the SF2 layer, the VL transition can still
// change the pitch and filter. The stereo gain cannot replace those ticks.
@Test func volumeLFOAllowsTheVLTouchTransitionToFinish() throws {
    func play(_ depth: Int, prepared: Bool) throws -> [Float] {
        let generators: [Fixture.Generator] = [(13, depth), (21, -32768), (22, -1238), (48, 90), (53, 0)]
        let data = Fixture.sf2(patches: [Fixture.piano, Fixture.drum, Wire.patch(0, 73, "Flute")],
                               zones: [.init(generators: Fixture.base + generators)])
        let raw = try Fixture.bank(data)
        let bank = prepared ? try raw.preparing([.init(bank: 0, program: 73)]) : raw
        let s = try vlPlayer(bank)
        s.send(touchSettings + native(19, 64) + flute + edits(2, address: 5) + a4)
        var pcm = s.render(frames: 4096)
        s.advance(frames: 10_137)
        pcm += s.render(frames: 4096)
        return pcm
    }
    let control = try play(0, prepared: false)
    let first = frequency(Array(control.prefix(8192)))
    let last = frequency(Array(control.suffix(8192)))
    #expect(first > last + 20)
    for prepared in [false, true] {
        let moving = try play(60, prepared: prepared)
        #expect(!moving.elementsEqual(control))
        #expect(abs(frequency(Array(moving.prefix(8192))) - first) < 1)
        #expect(abs(frequency(Array(moving.suffix(8192))) - last) < 1)
    }
}
