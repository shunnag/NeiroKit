// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let piano = SoundFontAddress(bank: 0, program: 0)
private let high = SoundFontAddress(bank: 0, program: 1)

private func time(_ frame: Int) -> UInt64 {
    AVAudioTime.hostTime(forSeconds: 10 + Double(frame) / 48_000)
}

private func block(_ live: LiveInstrument, frames: Int = 64, start: UInt64 = 0) -> [Float] {
    var pcm = [Float](repeating: .nan, count: frames * 2)
    pcm.withUnsafeMutableBufferPointer { live.render(into: $0, at: start) }
    return pcm
}

@Test func liveSchedulingTracksFramesNotBufferBoundaries() throws {
    let font = try Fixture.bank(Fixture.sf2(depth: 24))
    let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: font)
    // Reverse time order, simultaneous messages, and an exact boundary.
    #expect(live.send(0xb0, 120, 0, at: time(128)))
    #expect(live.send(0x90, 69, 127, at: time(37)))
    #expect(live.send(0x90, 72, 111, at: time(37)))
    #expect(live.send(0xb0, 7, 101, at: time(25)))
    let a = block(live, start: time(0))
    let b = block(live, start: time(64))
    let c = block(live, start: time(128))
    var expected = ref.render(frames: 25)
    ref.send([0xb0, 7, 101])
    expected += ref.render(frames: 12)
    ref.send([0x90, 69, 127, 72, 111])
    expected += ref.render(frames: 91)
    #expect(a + b == expected)
    #expect(peak(a) > 0)
    #expect(c.allSatisfy { $0 == 0 })
    #expect(live.overruns == 0)
}

@Test func liveFutureEventsNeverBlockImmediateOrLateNotes() throws {
    let font = try Fixture.bank()
    let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: font)
    #expect(live.send(0xb0, 120, 0, at: time(10_000)))
    _ = block(live, start: time(0))
    #expect(live.send(0x90, 60, 100, at: time(31)))
    #expect(live.send(0x90, 69, 107))
    var left = [Float](repeating: .nan, count: 83), right = left
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            live.render(left: l, right: r, at: time(64))
        }
    }
    ref.send([0x90, 60, 100, 69, 107])
    let expected = ref.render(frames: 83)
    #expect(zip(left, right).flatMap { [$0, $1] } == expected)
    #expect(peak(expected) > 0)
    live.panic()
    #expect(live.send(0x90, 70, 110))
    #expect(peak(block(live, start: time(10_000))) > 0)
}

@Test func liveFixedPresetAndProgramSelection() throws {
    let ready = try Fixture.bank().preparing([piano, high])
    let fixed = try LiveInstrument(prepared: ready, sampleRate: 44_000, fixedPreset: high)
    let normal = try LiveInstrument(prepared: ready, sampleRate: 44_000)
    for s in [fixed, normal] {
        #expect(s.send(0xc0, 0, port: .b))
        #expect(s.send(0x90, 69, 127, port: .b))
    }
    #expect(abs(frequency(block(fixed, frames: 4_400)) - 880) < 1)
    #expect(abs(frequency(block(normal, frames: 4_400)) - 440) < 1)
    fixed.panic()
    #expect(fixed.send(0x99, 69, 127))
    #expect(abs(frequency(block(fixed, frames: 4_400)) - 880) < 1)
    normal.panic()
    #expect(normal.send(0xc0, 1, at: time(0)))
    #expect(normal.send(0x90, 69, 127, at: time(0)))
    #expect(abs(frequency(block(normal, frames: 4_400, start: time(0))) - 880) < 1)
}

@Test func liveOverflowStopsNotesAndAllowsRecovery() throws {
    let live = try LiveInstrument(soundFont: Fixture.bank(), preset: piano, sampleRate: 48_000)
    #expect(live.send(0x90, 69, 125))
    #expect(peak(block(live)) > 0)
    for _ in 0..<1024 { try #require(live.send(0xb0, 1, 1)) }
    #expect(!live.send(0x80, 69))
    #expect(live.overruns == 1)
    #expect(block(live).allSatisfy { $0 == 0 })
    #expect(live.send(0x90, 61, 127))
    #expect(peak(block(live)) > 0)
    // Future events use a separate fixed-size calendar.
    for _ in 0..<1024 { try #require(live.send(0x90, 69, 110, at: time(8_000))) }
    _ = block(live, start: time(0))
    #expect(live.send(0x80, 61))
    #expect(block(live, start: time(64)).allSatisfy { $0 == 0 })
    #expect(live.overruns == 2)
    #expect(block(live, start: time(8_000)).allSatisfy { $0 == 0 })
}

@Test func liveRequiresPreparedSamplesAndValidInput() throws {
    let font = try Fixture.bank()
    let ready = try font.preparing([piano])
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: font, sampleRate: 48_000) }
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: ready, sampleRate: .nan) }
    #expect(throws: NeiroError.self) { try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: high) }
    #expect(throws: NeiroError.self) {
        try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: piano,
                           configuration: .init(profile: .xg))
    }
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
    #expect(!live.send(0x01, 0))
    #expect(!live.send(0xf0, 0))
    #expect(!live.send(0x80, 0x80))
    #expect(!live.send(0x90, 0, 128))
    #expect(live.overruns == 0)
    #expect(neiro_live_retain(nil) == nil)
    #expect(neiro_live_send(nil, 0, 0x90, 60, 80, 0) == 0)
    #expect(neiro_live_create(nil, nil, nil) == nil)
    neiro_live_panic(nil)
    neiro_live_free(nil)
}

@Test func anOverdueNoteOffCannotOvertakeAnImmediateNoteOn() throws {
    let live = try LiveInstrument(soundFont: Fixture.bank(), preset: piano, sampleRate: 48_000)
    #expect(live.send(0x90, 69, 127))
    #expect(live.send(0x80, 69, 0, at: time(1)))
    #expect(block(live, frames: 128, start: time(50)).allSatisfy { $0 == 0 })
}

@Test func expressionMatchesFullUpdatesWithAndWithoutCustomModulators() throws {
    // Hook the same sources to unrelated destinations, including an amount
    // source. Polyphonic pressure is unused and forces a full recalculation.
    let custom = [[0x008b, 17, -400, 0, 0], [0x020e, 8, 800, 0x0081, 0],
                  [0x000d, 52, 120, 0, 0], [0x0087, 38, 1200, 0, 0],
                  [0x0082, 48, 240, 0, 0], [0x0084, 52, 74, 0x008d, 0]]
    for routes in [[], custom] {
        let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: routes)
        let font = try Fixture.bank(Fixture.sf2(zones: [zone]))
        let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
        let ref = try Synthesizer(soundFont: font)
        var expected = [Float]()
        func step(_ messages: [[UInt8]], _ frames: Int) {
            for bytes in messages {
                #expect(live.send(bytes[0], bytes[1], bytes.count == 3 ? bytes[2] : 0, at: time(expected.count / 2)))
                ref.send(bytes)
            }
            ref.send([0xa0, 69, 0])
            expected += ref.render(frames: frames)
        }
        step([[0x90, 69, 100], [0xb0, 67, 127], [0x90, 50, 110]], 79)
        step([[0xb0, 1, 102], [0xd0, 49], [0xe0, 16, 31], [0xb0, 11, 100]], 313)
        step([[0xb0, 2, 92]], 89)
        step([[0xb0, 4, 76]], 21)
        step([[0xb0, 13, 101]], 113)
        step([[0xb0, 2, 0], [0xb0, 4, 13]], 29)
        step([[0xb0, 7, 0]], 11)
        step([[0xb0, 7, 81], [0xb0, 11, 72]], 119)
        step([[0xe0, 0, 94]], 33)
        step([[0xd0, 125]], 117)
        step([[0xb0, 11, 103], [0xb0, 10, 85], [0xb0, 1, 14]], 97)
        step([[0x80, 50, 0], [0xb0, 7, 92], [0x80, 69, 0]], 71)
        step([[0xb0, 11, 87]], 2048)
        let rendered = block(live, frames: expected.count / 2, start: time(0))
        #expect(peak(expected) > 0)
        #expect(rendered.elementsEqual(expected))
    }
}

@Test func continuousControlsRespectPedalAndNoteBarriers() throws {
    let ready = try Fixture.bank(Fixture.sf2(depth: 24)).preparing([piano, high])
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: .init(profile: .xg))
    let ref = try Synthesizer(soundFont: ready, configuration: .init(profile: .xg))
    func event(_ status: UInt8, _ a: UInt8, _ b: UInt8, frame: Int, port: MIDIPort = .a) {
        #expect(live.send(status, a, b, port: port, at: time(frame)))
        let bytes = (status & 0xe0) == 0xc0 ? [status, a] : [status, a, b]
        ref.send(bytes, port: port)
    }
    for port in MIDIPort.allCases {
        event(0x90, 62, 110, frame: 0, port: port)
        event(0x91, 69, 98, frame: 0, port: port)
    }
    var expected = ref.render(frames: 57)
    for n: UInt8 in 0..<16 {
        event(0xb0, 1, n, frame: 57)
        event(0xd1, 127 - n, 0, frame: 57)
        event(0xe0, n, 64 + n, frame: 57, port: .b)
        event(0xb1, 11, 87 + n, frame: 57, port: .b)
    }
    event(0xb0, 72, 89, frame: 57)
    event(0x80, 62, 0, frame: 57)
    event(0xb0, 72, 15, frame: 57)
    event(0xb1, 64, 127, frame: 57)
    event(0x81, 69, 0, frame: 57)
    event(0xb1, 72, 78, frame: 57)
    event(0xb1, 64, 0, frame: 57)
    expected += ref.render(frames: 32)
    event(0xb0, 7, 0, frame: 89, port: .b)
    event(0xb1, 11, 0, frame: 89, port: .b)
    expected += ref.render(frames: 2048)
    let rendered = block(live, frames: expected.count / 2, start: time(0))
    #expect(rendered.elementsEqual(expected))
    #expect(live.overruns == 0)
}

@Test func trimmedLayersCanReuseHolesAndStealOldVoicesInTheSameBurst() throws {
    func font(delay: Int) throws -> SoundFont {
        let base: [Fixture.Generator] = [(33, delay), (34, -32768), (35, -32768), (38, -7200), (54, 1)]
        return try Fixture.bank(Fixture.sf2(zones: [
            .init(generators: base + [(53, 0)]),
            .init(generators: base + [(53, 1)])
        ]))
    }
    let live = try LiveInstrument(soundFont: font(delay: -12000), preset: piano, sampleRate: 48_000,
                                  polyphony: 7, trimDefaultDelay: true)
    let ref = try Synthesizer(soundFont: font(delay: -32768), polyphony: 7)
    func send(_ status: UInt8, _ key: UInt8, _ velocity: UInt8) {
        #expect(live.send(status, key, velocity))
        ref.send([status, key, velocity])
    }
    for key: UInt8 in 51...67 {
        send(0x90, key, 117)
        send(0x91, 69, 120)
        send(0x92, 72, 109)
        send(0xb1, 120, 0)
        send(0x93, 77, 93)
        send(0x94, 79, 94)
        let expected = ref.render(frames: 137)
        #expect(peak(expected) > 0)
        #expect(block(live, frames: 137).elementsEqual(expected))
    }
}

@Test func optionalDelayTrimPreservesTheAttackAndLayerTiming() throws {
    // Include pitch and filter modulation so advancing the volume clock
    // alone would produce the wrong waveform.
    for rate in [8_000, 44_100, 48_000, 96_000, 384_000] {
        let delay = Int((Double(rate) / 1024).rounded())
        for (firstDelay, skip) in [(-12_000, delay), (-32_768, 0), (-9_600, 0)] {
            let common: [Fixture.Generator] = [
                (7, 201), (8, 9_100), (11, 702), (25, -9_800),
                (34, -10_200), (35, -32768), (38, -7200), (54, 1)
            ]
            let data = Fixture.sf2(depth: 24, zones: [
                .init(generators: common + [(33, firstDelay), (53, 0)]),
                .init(generators: common + [(33, -8_400), (53, 1)])
            ])
            let bank = try Fixture.bank(data)
            let ref = try Synthesizer(soundFont: bank, sampleRate: rate)
            let raw = try LiveInstrument(soundFont: bank, preset: piano, sampleRate: Double(rate))
            let fast = try LiveInstrument(soundFont: bank, preset: piano, sampleRate: Double(rate),
                                          trimDefaultDelay: true)
            ref.send([0x90, 69, 110])
            #expect(raw.send(0x90, 69, 110))
            #expect(fast.send(0x90, 69, 110))
            let expected = ref.render(frames: 4096 + skip)
            #expect(peak(expected) > 0)
            #expect(expected.prefix(skip * 2).allSatisfy { $0 == 0 })
            #expect(block(raw, frames: 4096 + skip).elementsEqual(expected))
            let result = block(fast, frames: 4096)
            #expect(result.elementsEqual(expected.dropFirst(skip * 2)))
        }
    }
}

@Test func partiallyConsumedScheduleAcceptsEarlierInputAndCompactsAtCapacity() throws {
    let font = try Fixture.bank()
    let live = try LiveInstrument(soundFont: font, preset: piano, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: font)
    // Fill a sorted run. Only the first two entries are due initially.
    #expect(live.send(0x90, 69, 127, at: time(0)))
    #expect(live.send(0xb0, 7, 111, at: time(12)))
    for _ in 0..<1021 { try #require(live.send(0xb0, 11, 100, at: time(91))) }
    #expect(live.send(0xb0, 120, 0, at: time(100)))
    let a = block(live, frames: 40, start: time(0))
    // First two have left the buffer. The third send below must wait
    // until the first of the newly scheduled notes has been consumed.
    #expect(live.send(0x90, 60, 91, at: time(60)))
    #expect(live.send(0x90, 65, 87, at: time(60)))
    let b = block(live, frames: 32, start: time(40))
    #expect(live.send(0x90, 70, 114, at: time(77)))
    let c = block(live, frames: 54, start: time(72))
    ref.send([0x90, 69, 127])
    var expected = ref.render(frames: 12)
    ref.send([0xb0, 7, 111])
    expected += ref.render(frames: 48)
    ref.send([0x90, 60, 91, 65, 87])
    expected += ref.render(frames: 17)
    ref.send([0x90, 70, 114])
    expected += ref.render(frames: 14)
    ref.send([0xb0, 11, 100])
    expected += ref.render(frames: 9)
    ref.send([0xb0, 120, 0])
    expected += ref.render(frames: 26)
    #expect((a + b + c).elementsEqual(expected))
    #expect(live.overruns == 0)
}

@Test func coincidentControlBurstsMatchTheOriginalMIDIOrder() throws {
    let ready = try Fixture.bank(Fixture.sf2(depth: 24)).preparing([piano, high])
    for profile in [MIDIProfile.gm, .xg, .xgLite, .xgLiteExtended, .sc88Pro] {
        let config = MIDIConfiguration(profile: profile)
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
        let ref = try Synthesizer(soundFont: ready, configuration: config)
        var expected: [Float] = []
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8, _ port: MIDIPort = .a) {
            #expect(live.send(status, a, b, port: port, at: time(expected.count / 2)))
            ref.send(status & 0xe0 == 0xc0 ? [status, a] : [status, a, b], port: port)
        }
        func burst(_ channel: UInt8, _ port: MIDIPort, _ count: Int) {
            for i in 0..<count {
                let v = UInt8((i * 13 + count) & 127)
                switch i % 5 {
                case 0: send(0xe0 | channel, v, 32 + v / 2, port)
                case 1: send(0xb0 | channel, 11, v, port)
                case 2: send(0xd0 | channel, v, 0, port)
                case 3: send(0xb0 | channel, 1, v, port)
                default: send(0xb0 | channel, 7, 127 - v, port)
                }
            }
        }
        send(0x90, 60, 95)
        send(0x91, 64, 97)
        send(0x90, 69, 102, .b)
        expected += ref.render(frames: 17)
        burst(0, .a, 256)
        burst(1, .a, 14)
        burst(0, .b, 25)
        expected += ref.render(frames: 51)
        burst(0, .a, 19)
        send(0xb0, 64, 127)
        send(0x80, 60, 0)
        burst(0, .a, 33)
        send(0xc0, 1, 0)
        send(0x90, 76, 104)
        burst(0, .a, 127)
        send(0xb0, 64, 0)
        expected += ref.render(frames: 5)
        burst(0, .a, 18)
        expected += ref.render(frames: 1600)
        let result = block(live, frames: expected.count / 2, start: time(0))
        #expect(result.elementsEqual(expected))
        #expect(live.overruns == 0)
    }
}

@Test func coincidentControlsPreserveGSInsertControllerChanges() throws {
    let ready = try Fixture.bank().preparing([piano])
    let config = MIDIConfiguration(profile: .sc88Pro)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let ref = try Synthesizer(soundFont: ready, configuration: config)
    for payload: [UInt8] in [[0x40, 0x41, 0x22, 1], [0x40, 3, 0, 1, 0], [0x40, 3, 0x1b, 1],
                             [0x40, 3, 0x1c, 127], [0x40, 3, 0x1d, 0x61], [0x40, 3, 0x1e, 0]] {
        let sx = Wire.gs(payload)
        #expect(live.sendSystemExclusive(sx))
        ref.send(sx)
    }
    #expect(live.send(0x90, 60, 99))
    ref.send([0x90, 60, 99])
    for n: UInt8 in 0..<90 {
        #expect(live.send(0xb0, 1, n))
        #expect(live.send(0xe0, 0, 120 - n))
        ref.send([0xb0, 1, n, 0xe0, 0, 120 - n])
    }
    #expect(block(live, frames: 512).elementsEqual(ref.render(frames: 512)))
    #expect(live.overruns == 0)
}

@Test func repeatedFullControlQueuesCanBeReused() throws {
    let ready = try Fixture.bank().preparing([piano])
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
    let ref = try Synthesizer(soundFont: ready)
    for _ in 0..<3 {
        for i in 0..<1024 {
            let value = UInt8(i & 127)
            #expect(live.send(0xb0, 7, value))
        }
        #expect(block(live).allSatisfy { $0 == 0 })
        ref.send([0xb0, 7, 127])
        _ = ref.render(frames: 64)
    }
    #expect(live.send(0x90, 60, 104))
    ref.send([0x90, 60, 104])
    #expect(block(live).elementsEqual(ref.render(frames: 64)))
    #expect(live.overruns == 0)
}

@Test func livePartControllersAndPitchEGTrackMIDIBoundaries() throws {
    let ready = try Fixture.bank().preparing([piano])
    for profile in [MIDIProfile.sc88Pro, .xg] {
        let config = MIDIConfiguration(profile: profile)
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
        let ref = try Synthesizer(soundFont: ready, configuration: config)
        var reference: [Float] = []
        func channel(_ status: UInt8, _ a: UInt8, _ b: UInt8 = 0) {
            #expect(live.send(status, a, b, at: time(reference.count / 2)))
            ref.send(status == 0xd0 ? [status, a] : [status, a, b])
        }
        func sysex(_ bytes: [UInt8]) {
            #expect(live.sendSystemExclusive(bytes, at: time(reference.count / 2)))
            ref.send(bytes)
        }
        if profile == .sc88Pro {
            for (address, value): (UInt8, UInt8) in [(3, 119), (4, 72), (0x1a, 37),
                                                      (0x27, 11), (0x28, 45), (0x30, 66), (0x41, 54)] {
                sysex(Wire.gs([0x40, 0x21, address, value]))
            }
            sysex(Wire.gs([0x40, 0x11, 0x1f, 11]))
        } else {
            for (address, value): (UInt8, UInt8) in [(0x69, 0), (0x6a, 70), (0x6b, 119),
                                                      (0x6c, 35), (0x53, 66), (0x4e, 54)] {
                sysex(Wire.xg([8, 0, address, value]))
            }
        }
        channel(0xb0, 91, 0)
        channel(0x90, 60, 98)
        channel(0x90, 69, 119)
        for frameCount in [7, 63, 11, 111, 257, 511, 1, 15, 2048] {
            reference += ref.render(frames: frameCount)
            for i in 0..<24 {
                let v = UInt8((i * 23 + frameCount) & 127)
                channel(0xd0, v)
                channel(0xb0, 1, 127 - v)
                channel(0xe0, v, v)
                channel(0xb0, 11, 32 + v / 2)
            }
            channel(0xa0, 69, UInt8(frameCount & 127))
            if frameCount == 63 { channel(0xb0, 64, 127); channel(0x80, 69) }
            if frameCount == 257 { channel(0xb0, 64, 0) }
        }
        channel(0x80, 60)
        reference += ref.render(frames: 1800)
        #expect(peak(reference) > 0.01)
        var rendered: [Float] = []
        while rendered.count < reference.count {
            let frames = min(64, (reference.count - rendered.count) / 2)
            rendered += block(live, frames: frames, start: time(rendered.count / 2))
        }
        #expect(rendered.elementsEqual(reference))
        #expect(live.overruns == 0)
    }
}

@Test func liveDelayTrimIncludesBothEndsOfASparseVoicePool() throws {
    // Two layers with one exclusive group and one shared delay on the same
    // MIDI key. Trimming must preserve their sample alignment and order.
    func font(_ delay: Int) throws -> SoundFont {
        let zone: [Fixture.Generator] = [(34, -32768), (35, -32768), (38, -7200), (54, 1)]
        return try Fixture.bank(Fixture.sf2(zones: [
            .init(generators: [(33, delay)] + zone + [(53, 0)]),
            .init(generators: [(33, delay)] + zone + [(57, 1), (53, 1)])
        ]))
    }
    let lead = try font(-12000), instant = try font(-32768)
    for capacity in [4, 65, 256, 1024] {
        let live = try LiveInstrument(soundFont: lead, preset: piano, sampleRate: 48_000,
                                      polyphony: capacity, trimDefaultDelay: true)
        let ref = try Synthesizer(soundFont: instant, sampleRate: 48_000, polyphony: capacity)
        for key: UInt8 in [45, 55, 69, 72, 77, 68, 46] {
            #expect(live.send(0x90, key, 115))
            ref.send([0x90, key, 115])
            let expected = ref.render(frames: 193)
            #expect(peak(expected) > 0)
            #expect(block(live, frames: 193).elementsEqual(expected))
            #expect(live.send(0x80, key, 0))
            ref.send([0x80, key, 0])
            #expect(block(live, frames: 97).elementsEqual(ref.render(frames: 97)))
        }
        #expect(live.overruns == 0)
    }
}

@Test func liveBatchesRespectPortOrderAndTheFirstFrameAcrossRingWrap() throws {
    let ready = try Fixture.bank().preparing([piano, high])
    for port: MIDIPort in [.a, .b] {
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
        let separate = try LiveInstrument(prepared: ready, sampleRate: 48_000)
        for _ in 0..<1021 { try #require(live.send(0xd5, 0)) }
        #expect(block(live, frames: 1) == block(separate, frames: 1))
        let events: [[UInt8]] = [
            [0xc0, 1], [0xb0, 7, 93], [0xd0, 12], [0x90, 60, 113], [0x90, 64, 77],
            [0x90, 67, 97], [0x80, 60, 0], [0xa0, 67, 80], [0xe0, 0, 65]
        ]
        // A later timestamp enters first, switching the scheduler to a heap.
        for synth in [live, separate] {
            try #require(synth.send(0xb0, 120, 0, port: port, at: time(192)))
        }
        var bytes = events.flatMap { $0 }
        let ok = bytes.withUnsafeMutableBufferPointer { buffer in
            let accepted = live.sendChannelMessages(UnsafeBufferPointer(buffer), port: port, at: time(64))
            buffer.update(repeating: 0xff) // Reuse the exact storage before rendering.
            return accepted
        }
        try #require(ok)
        for e in events {
            try #require(separate.send(e[0], e[1], e.count == 2 ? 0 : e[2], port: port, at: time(64)))
        }
        for (offset, n) in [(0,64), (64,1), (65,127), (192,32)] {
            let out = block(live, frames: n, start: time(offset))
            #expect(out == block(separate, frames: n, start: time(offset)))
            if offset == 65 { #expect(peak(out) > 0) }
            if offset == 0 || offset == 192 { #expect(peak(out) == 0) }
        }
        #expect(live.overruns == 0)
    }
}

@Test func liveBatchesRejectAllBytesOnErrorAndRecoverAfterOverflow() throws {
    let file = try Fixture.bank()
    let live = try LiveInstrument(soundFont: file, preset: piano, sampleRate: 48_000)
    try #require(live.send(0x90, 69, 120))
    let bad: [[UInt8]] = [
        [], [0x90], [0xc0, 0x80], [0x90, 60], [0x90, 69, 0x80], [0xd0, 1, 0],
        [0x90, 60, 120, 64, 120], [0xb0, 120, 0, 0xfe], [0xf0, 1, 0xf7], [0xf8]
    ]
    for bytes in bad { #expect(!live.sendChannelMessages(bytes)) }
    let full = Array<[UInt8]>(repeating: [0xd0, 0], count: 1024).flatMap { $0 }
    #expect(!live.sendChannelMessages(full + [0xc0, 0]))
    #expect(live.overruns == 0)
    #expect(peak(block(live)) > 0) // The invalid batch did not silence the note.
    try #require(live.sendChannelMessages(full))
    #expect(!live.sendChannelMessages([0x80, 69, 0, 0x90, 70, 120]))
    #expect(live.overruns == 1)
    #expect(peak(block(live)) == 0)
    let wide = Array<[UInt8]>(repeating: [0xb0, 11, 116], count: 1023).flatMap { $0 }
    #expect(live.sendChannelMessages(wide + [0x90, 70, 100]))
    #expect(peak(block(live)) > 0)
    #expect(live.overruns == 1)
}

@Test func liveInputRefreshPreservesScheduledFramesAndPlanarOutput() throws {
    let bank = try Fixture.bank().preparing([piano, high])
    let one = try LiveInstrument(prepared: bank, sampleRate: 48_000)
    let repeated = try LiveInstrument(prepared: bank, sampleRate: 48_000)
    #expect(!repeated.refreshesInputDuringRender)
    repeated.refreshesInputDuringRender = true
    #expect(repeated.refreshesInputDuringRender)
    for p in [one, repeated] {
        try #require(p.send(0xfe, 0))
        try #require(p.send(0xb1, 120, 0, port: .b, at: time(119)))
        try #require(p.send(0x90, 74, 100, at: time(77)))
        try #require(p.send(0xb0, 11, 77, at: time(257)))
        try #require(p.sendChannelMessages([0x91, 66, 96, 0x91, 71, 110], port: .b, at: time(19)))
    }
    var start = 0
    for count in [65, 127, 512, 17, 2048, 12_345, 256] {
        var left = [Float](repeating: .nan, count: count), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                repeated.render(left: l, right: r, at: time(start))
            }
        }
        let expected = block(one, frames: count, start: time(start))
        let actual = zip(left, right).flatMap { [$0.bitPattern, $1.bitPattern] }
        #expect(actual == expected.map(\.bitPattern))
        #expect(repeated.lastRenderFrameCount == count)
        start += count
    }
    repeated.refreshesInputDuringRender = false
    #expect(!repeated.refreshesInputDuringRender)
    #expect(repeated.overruns == 0)
}

@Test func shortSpansBetweenMIDIEventsMatchFileBackedRendering() throws {
    // Two voices sustain while messages for the third split one render
    // into every length from 1 through 15. Include a long continuation
    // so that an extra phase or filter step is audible in later samples.
    let zone = Fixture.Zone(generators: [(8, 8_400), (9, 55)] + Fixture.base + [(53, 0)])
    for depth in [16, 24] {
        let bank = try Fixture.bank(Fixture.sf2(depth: depth, zones: [zone]))
        let prepared = try bank.preparing([piano])
        for profile in [MIDIProfile.sc88Pro, .xg] {
            let config = MIDIConfiguration(profile: profile)
            let host = try Synthesizer(soundFont: bank, polyphony: 64, configuration: config)
            let live = try LiveInstrument(prepared: prepared, sampleRate: 48_000, configuration: config)
            live.refreshesInputDuringRender = true
            let notes: [UInt8] = [0x90, 53, 101, 0x90, 65, 95, 0x91, 69, 83]
            host.send(notes)
            try #require(live.sendChannelMessages(notes, at: time(0)))
            var cursor = 173
            var expected = host.render(frames: cursor)
            for length in 1...15 {
                let pan = UInt8(length * 7)
                host.send([0xb1, 10, pan])
                try #require(live.send(0xb1, 10, pan, at: time(cursor)))
                expected += host.render(frames: length)
                cursor += length
            }
            host.send([0x81, 69, 0])
            try #require(live.send(0x81, 69, 0, at: time(cursor)))
            expected += host.render(frames: 512 - cursor)
            let actual = block(live, frames: 512, start: time(0))
            #expect(peak(expected) > 0)
            #expect(actual.elementsEqual(expected) { $0.bitPattern == $1.bitPattern })
            #expect(live.overruns == 0)
        }
    }
}
