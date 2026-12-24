// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private func breathSettings(_ profile: MIDIProfile = .xg) -> MIDIConfiguration {
    var c = MIDIConfiguration(profile: profile)
    c.useBreathForVLPressure = true
    return c
}

private func pressureMessages(_ part: UInt8, _ source: UInt8 = 2, _ depth: UInt8 = 127) -> [UInt8] {
    Wire.xg([9, part, 3, source]) + Wire.xg([9, part, 4, depth])
}

private func pressureBank() throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 73, "Flute"), Fixture.drum]))
}

private let selected = Wire.select(97, 113, 73)
private let play: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 119]

@Test func vlBreathJSONDoesNotChangeLegacyConfigurations() throws {
    let plain = try JSONDecoder().decode(MIDIConfiguration.self, from: Data("{}".utf8))
    #expect(!plain.useBreathForVLPressure)
    #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("useBreathForVLPressure"))
    var c = breathSettings(.automatic)
    c.useGMForMissingVL = true
    c.extendMelodicRange = true
    let encoded = try JSONEncoder().encode(c)
    #expect(try JSONDecoder().decode(MIDIConfiguration.self, from: encoded) == c)
    let bad = Data(#"{"useBreathForVLPressure":1}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(MIDIConfiguration.self, from: bad) }
}

@Test func vlBreathMatchesExplicitEditsOnAllSixteenPartsAndAfterReset() throws {
    let bank = try pressureBank()
    for mode: MIDIProfile in [.automatic, .xg] {
        let a = try Synthesizer(soundFont: bank, configuration: breathSettings(mode))
        let b = try Synthesizer(soundFont: bank, configuration: .init(profile: mode))
        for reset: [UInt8] in [[], Wire.xgOn, Wire.xg([0, 0, 0x7f, 0])] {
            a.reset()
            b.reset()
            a.send(reset)
            b.send(reset)
            if mode == .automatic && reset.isEmpty {
                #expect(try a.snapshot() == b.snapshot())
                continue
            }
            for i: UInt8 in 0..<16 { b.send(pressureMessages(i)) }
            // End both streams in the same parser state.
            let on = selected + play
            a.send(on)
            b.send(on)
            #expect(try a.snapshot() == b.snapshot())
            var x: [Float] = [], y: [Float] = []
            for level: UInt8 in [127, 79, 41, 0, 65, 127] {
                a.send([0xb0, 2, level])
                b.send([0xb0, 2, level])
                x.append(contentsOf: a.render(frames: 997))
                y.append(contentsOf: b.render(frames: 997))
                if level == 0 { #expect(x.suffix(128).allSatisfy { $0 == 0 }) }
            }
            #expect(peak(x) > 0.05)
            #expect(x == y)
        }
    }
}

@Test func vlBreathRespectsLaterSourceDepthDeviceAndControllerResets() throws {
    let s = try Synthesizer(soundFont: pressureBank(), configuration: breathSettings())
    s.send([0xb0, 2, 0] + selected + play)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send(Wire.xg([9, 0, 3, 0], id: 0x11))
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send(Wire.xg([9, 0, 3, 0]))
    #expect(peak(s.render(frames: 1024)) > 0.05)
    s.send(pressureMessages(0, 96) + [0xd0, 0])
    _ = s.render(frames: 128)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send([0xd0, 127])
    #expect(peak(s.render(frames: 1024)) > 0.05)
    s.send(pressureMessages(0, 2, 64))
    #expect(peak(s.render(frames: 1024)) > 0.05)
    s.send(pressureMessages(0))
    _ = s.render(frames: 128)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send([0xb0, 121, 0])
    #expect(peak(s.render(frames: 1024)) > 0.05)
}

@Test func vlBreathKeepsRegularVoicesPortBAndOtherProfilesIntact() throws {
    let bank = try pressureBank()
    for mode: MIDIProfile in [.automatic, .gm, .xg, .xgLite, .xgLiteExtended, .sc55, .sc88Pro] {
        let a = try Synthesizer(soundFont: bank, configuration: breathSettings(mode))
        let b = try Synthesizer(soundFont: bank, configuration: .init(profile: mode))
        if mode != .xg { #expect(try a.snapshot() == b.snapshot()) }
        for port: MIDIPort in [.a, .b] {
            let pick = mode == .xg && port == .a ? Wire.select(0, 0, 73) : selected
            let bytes = pick + [0xb0, 2, 0] + play
            a.send(bytes, port: port)
            b.send(bytes, port: port)
            let actual = a.render(frames: 1537)
            #expect(actual == b.render(frames: 1537))
            if mode == .xg { #expect(peak(actual) > 0.05) }
            a.reset()
            b.reset()
        }
    }
}

@Test func vlBreathRestoresTheSavedSourceAndKeepsTheHostsResetDefault() throws {
    let bank = try pressureBank()
    let a = try Synthesizer(soundFont: bank, configuration: breathSettings())
    let b = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    a.send(selected + [0xb0, 2, 0])
    b.send(selected + [0xb0, 2, 0])
    let active = try a.snapshot(), inactive = try b.snapshot()
    #expect(active != inactive)
    try a.restore(inactive)
    try b.restore(active)
    for swap in [true, false] {
        if !swap {
            a.reset()
            b.reset()
        }
        let bytes = selected + [0xb0, 2, 0] + play
        a.send(bytes)
        b.send(bytes)
        #expect((peak(a.render(frames: 1024)) > 0.05) == swap)
        #expect((peak(b.render(frames: 1024)) > 0.05) != swap)
    }
}

@Test func vlBreathLiveInputMatchesTheFileSelectionAndExplicitPressure() throws {
    let bank = try pressureBank()
    let config = breathSettings(.automatic)
    let events: [MIDIFile.Event] = [
        .init(time: 0, bytes: Wire.xgOn, port: 0),
        .init(time: 0, bytes: selected, port: 0),
        .init(time: 0, bytes: [0x90, 69, 119], port: 0)
    ]
    let file = try MIDIFile(events: events, duration: 1)
    let ready = try bank.preparing(for: file, configuration: config)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let expected = try Synthesizer(soundFont: bank, sampleRate: 48_000)
    expected.send(Wire.xgOn + pressureMessages(0) + selected + [0x90, 69, 119])
    #expect(live.sendSystemExclusive(Wire.xgOn))
    #expect(live.send(0xb0, 0, 97))
    #expect(live.send(0xb0, 32, 113))
    #expect(live.send(0xc0, 73))
    #expect(live.send(0x90, 69, 119))
    for (i, frames) in [64, 37, 128, 1024, 63].enumerated() {
        let level: UInt8 = [101, 4, 0, 127, 64][i]
        #expect(live.send(0xb0, 2, level))
        expected.send([0xb0, 2, level])
        var audio = [Float](repeating: .nan, count: frames * 2)
        audio.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(audio == expected.render(frames: frames))
        if i == 3 { #expect(peak(audio) > 0.05) }
    }
    #expect(live.overruns == 0)
}

@Test func vlBreathCFlagCoexistsWithGMSubstitutionAndTheRangeOption() throws {
    let bytes = Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 56, "Trumpet"), Wire.patch(0, 73, "Flute")])
    let bank = try #require(bytes.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
    defer { neiro_bank_free(bank) }
    let s = try #require(neiro_synth_create(bank, 48_000, 8))
    defer { neiro_synth_free(s) }
    let flags = UInt32(NEIRO_VL_BREATH_PRESSURE.rawValue | NEIRO_VL_GM_FALLBACK.rawValue | NEIRO_EXTEND_MELODIC_RANGE.rawValue)
    #expect(neiro_synth_configure_options(s, NEIRO_XG.rawValue, 0, nil, 0, flags, nil) == 1)
    let on = Wire.select(33, 1, 4) + [0xb0, 2, 0] + play
    neiro_synth_send(s, on, on.count)
    var buffer = [Float](repeating: .nan, count: 2048)
    neiro_synth_render(s, &buffer, 1024)
    #expect(peak(buffer) == 0)
    #expect(neiro_synth_configure_options(s, NEIRO_XG.rawValue, 0, nil, 0, flags | 8, nil) == 0)
    neiro_synth_send(s, [0xb0, 2, 127], 3)
    neiro_synth_render(s, &buffer, 1024)
    #expect(peak(buffer) > 0.05)
    #expect(neiro_synth_configure(s, NEIRO_XG.rawValue, 0, nil, 0) == 1)
    let legacy = selected + [0xb0, 2, 0] + play
    neiro_synth_send(s, legacy, legacy.count)
    neiro_synth_render(s, &buffer, 1024)
    #expect(peak(buffer) > 0.05)
}

@Test func vlLiveExpressionCanControlBothLevelAndBreath() throws {
    let bank = try pressureBank()
    let ready = try bank.preparing([.init(bank: 0, program: 0)])
    let settings = breathSettings()
    let live = try LiveInstrument(prepared: ready, sampleRate: 96_000, configuration: settings)
    let separate = try Synthesizer(soundFont: bank, sampleRate: 96_000, configuration: settings)
    // Route expression to the breath input. The reference supplies
    // the same value on two separate controllers and refreshes the zone.
    #expect(live.sendSystemExclusive([0xf0, 0x43, 0x10, 0x57, 0, 0, 0x0b, 1, 0xf7]))
    let start: [UInt8] = [0xb0, 0, 97, 0xb0, 32, 112, 0xc0, 0, 0xb0, 91, 0, 0x90, 69, 111]
    #expect(live.sendChannelMessages(start))
    separate.send(start)
    #expect(separate.selection()?.kind == .vl)
    var peaks = [Float]()
    for (i, level) in [UInt8(127), 84, 7, 0, 109, 52, 127].enumerated() {
        let sweep: [UInt8] = [0xb0, 74, 70 + UInt8(i), 0xb0, 71, 65, 0xb0, 10, 31,
                              0xb0, 1, 40, 0xe0, 20, 66, 0xb0, 7, 117]
        let data: [UInt8] = (i % 2 == 1 ? sweep : []) + [0xb0, 11, level]
        #expect(live.sendChannelMessages(data))
        separate.send([0xb0, 2, level] + data + [0xb0, 80, 0])
        let frames = [511, 17, 95, 513, 127, 1, 128][i]
        var output = [Float](repeating: .nan, count: 2 * frames)
        output.withUnsafeMutableBufferPointer { live.render(into: $0) }
        let expected = separate.render(frames: frames)
        #expect(output.elementsEqual(expected) { $0.bitPattern == $1.bitPattern })
        peaks.append(peak(output))
    }
    #expect(peaks[0] > 0 && peaks[3] == 0 && peaks[6] > 0)
    #expect(live.overruns == 0)
}

@Test func vlTouchPressureMatchesFullUpdatesAcrossTheHandover() throws {
    let bank = try pressureBank()
    let ready = try bank.preparing([.init(bank: 0, program: 73)])
    let settings = breathSettings()
    for rate in [44_100, 48_000, 96_000] {
        let live = try LiveInstrument(prepared: ready, sampleRate: Double(rate), configuration: settings)
        let ref = try Synthesizer(soundFont: bank, sampleRate: rate, configuration: settings)
        for (address, value): (UInt8, UInt8) in [(0x10, 2), (0x13, 0)] {
            let data: [UInt8] = [0xf0, 0x43, 0x10, 0x57, 0, 0, address, value, 0xf7]
            #expect(live.sendSystemExclusive(data))
            ref.send(data)
        }
        let on: [UInt8] = [0xb0, 0, 97, 0xb0, 32, 113, 0xc0, 73, 0xb0, 91, 0, 0x90, 64, 104]
        #expect(live.sendChannelMessages(on))
        ref.send(on)
        var result = [Float]()
        let end = Int((Double(rate) * 0.018).rounded())
        // Start a ramp just before the 18 ms transition ends. The
        // first post-transition block also crosses a control tick.
        let sizes = [197, end - 200, 1, 47, 17, 513, 61]
        for (i, n) in sizes.enumerated() {
            let pressure: UInt8 = [83, 0, 5, 127, 81, 98, 40][i]
            let data: [UInt8] = [0xd0, pressure, 0xb0, 10, 38, 0xb0, 11, 99]
            #expect(live.sendChannelMessages(data))
            ref.send(data + [0xb0, 80, 0])
            var output = [Float](repeating: .nan, count: 2 * n)
            output.withUnsafeMutableBufferPointer { live.render(into: $0) }
            var expected = [Float]()
            for j in stride(from: 0, to: n, by: 13) {
                expected += ref.render(frames: min(n - j, 13))
            }
            #expect(output.elementsEqual(expected) { $0.bitPattern == $1.bitPattern })
            result += output
        }
        #expect(peak(result) > 0 && live.overruns == 0)
    }
}
