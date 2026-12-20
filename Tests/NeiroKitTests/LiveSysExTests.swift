// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let piano = SoundFontAddress(bank: 0, program: 0)
private let mute: [UInt8] = [0xf0, 0x7f, 0x7f, 4, 1, 0, 0, 0xf7]
private let start: [UInt32] = [0x30127f7f, 0]
private let end: [UInt32] = [0x30340401, 0]

private func configured(_ bank: SoundFont? = nil) throws -> LiveInstrument {
    let ready = try (bank ?? Fixture.bank()).preparing([piano, .init(bank: 0, program: 1)])
    return try LiveInstrument(prepared: ready, sampleRate: 48_000)
}

private func clock(_ frame: Int) -> UInt64 {
    AVAudioTime.hostTime(forSeconds: 10 + Double(frame) / 48_000)
}

private func pcm(_ live: LiveInstrument, _ n: Int = 64, at time: UInt64 = 0) -> [Float] {
    var data = [Float](repeating: .nan, count: n * 2)
    data.withUnsafeMutableBufferPointer { live.render(into: $0, at: time) }
    return data
}

@discardableResult
private func packet(_ words: [UInt32], _ live: LiveInstrument, port: MIDIPort = .a,
                    group: UInt8? = nil, at time: UInt64 = 0) -> Int {
    var events = MIDIEventList()
    return withUnsafeMutablePointer(to: &events) { list in
        let cursor = MIDIEventListInit(list, ._1_0)
        _ = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, cursor, time, words.count, words)
        return live.receive(list, port: port, group: group)
    }
}

@Test func liveSysExUsesTheSameFrameAndMessageOrderAsTheSerialSynth() throws {
    let bank = try Fixture.bank()
    let live = try configured(bank)
    let ref = try Synthesizer(soundFont: bank)
    // In reverse time order, including simultaneous CC, mode switch, part
    // edit and Note On, then a master volume edit at a block boundary.
    #expect(live.sendSystemExclusive(mute, at: clock(128)))
    #expect(live.sendSystemExclusive(Wire.gs([0x40, 0, 4, 32]), at: clock(19)))
    #expect(live.send(0x90, 60, 80, at: clock(0)))
    #expect(live.send(0xb0, 11, 0, at: clock(37)))
    #expect(live.sendSystemExclusive(Wire.xgOn, at: clock(37)))
    var shift = Wire.xg([8, 0, 8, 52])
    #expect(shift.withUnsafeBufferPointer { live.sendSystemExclusive($0, at: clock(37)) })
    shift[shift.count - 2] = 76
    #expect(live.send(0x90, 69, 110, at: clock(37)))
    let actual = pcm(live, 31, at: clock(0)) + pcm(live, 97, at: clock(31))
    ref.send([0x90, 60, 80])
    var expected = ref.render(frames: 19)
    ref.send(Wire.gs([0x40, 0, 4, 32]))
    expected += ref.render(frames: 18)
    ref.send([0xb0, 11, 0] + Wire.xgOn + Wire.xg([8, 0, 8, 52]) + [0x90, 69, 110])
    expected += ref.render(frames: 91)
    #expect(peak(actual) > 0)
    #expect(actual.elementsEqual(expected))
    #expect(peak(pcm(live, at: clock(128))) == 0)
    #expect(live.overruns == 0)
}

@Test func liveSysExRejectsBadFramingAndHonorsTheFixedPreset() throws {
    let voice = try configured()
    let fixed = try LiveInstrument(soundFont: Fixture.bank(), preset: piano, sampleRate: 48_000)
    #expect(!fixed.sendSystemExclusive(Wire.xgOn))
    #expect(!fixed.sendSystemExclusive(mute))
    #expect(packet([0x30067f7f, 0x04010000], fixed) == 0)
    #expect(fixed.send(0x90, 69, 120))
    #expect(peak(pcm(fixed)) > 0)
    for bad: [UInt8] in [[], [0xf0, 0xf7], [0xf0, 7, 0x80, 0xf7], [0xf0, 7], [7, 1, 0xf7],
                         [0xf0] + Array(repeating: 1, count: 2049) + [0xf7]] {
        #expect(!voice.sendSystemExclusive(bad))
    }
    #expect(neiro_live_send_sysex(nil, 0, nil, 0, 0) == 0)
    #expect(voice.overruns == 0)
}

@Test func liveSysExQueueAdmissionIsAtomicAcrossAWrap() throws {
    let live = try configured()
    let large = [UInt8(0xf0)] + Array(repeating: UInt8(0x7d), count: 2048) + [0xf7]
    for _ in 0..<955 { try #require(live.send(0xb0, 1, 0)) }
    _ = pcm(live)
    // An exact fit, across the end of the physical ring.
    for _ in 0..<681 { try #require(live.send(0xb0, 1, 0)) }
    #expect(live.sendSystemExclusive(large))
    #expect(live.send(0x90, 69, 120))
    #expect(peak(pcm(live)) > 0)
    for _ in 0..<683 { try #require(live.send(0xb0, 1, 0)) }
    #expect(!live.sendSystemExclusive(large))
    #expect(live.overruns == 1)
    #expect(peak(pcm(live)) == 0)
    #expect(live.send(0x90, 69, 127))
    #expect(peak(pcm(live)) > 0)
}

@Test func umpSysEx7DeliversAtEndWithIndependentGroupsAndPorts() throws {
    let live = try configured()
    #expect(live.send(0x90, 69, 127))
    #expect(packet(start, live, at: clock(12)) == 1)
    #expect(packet([0x3f127e7f, 0], live, at: clock(14)) == 1)
    #expect(packet([0x30124310, 0], live, port: .b, at: clock(15)) == 1)
    #expect(packet([0x10f80000, 0x00100001, 0x21b00100], live, at: clock(18)) == 1)
    #expect(packet([0x30210400, 0], live, at: clock(28)) == 1)
    #expect(packet([0x30330100, 0], live, group: 1, at: clock(34)) == 0)
    #expect(peak(pcm(live, 40, at: clock(0))) > 0)
    #expect(packet([0x30330100, 0], live, at: clock(57)) == 1)
    let result = pcm(live, 32, at: clock(40))
    #expect(peak(Array(result.prefix(34))) > 0)
    #expect(result.dropFirst(34).allSatisfy { $0 == 0 })
    // The GM reset buffered on group 15 must still be intact.
    #expect(packet([0x3f320901, 0, 0x2f90457f], live) == 2)
    #expect(peak(pcm(live)) > 0)
}

@Test func umpSysEx7DiscardsInterruptedInvalidAndStaleMessages() throws {
    let live = try configured()
    for interruption: [UInt32] in [
        [0x20b00100], [0x10f30000], [0x30f00000, 0], [0x30270000, 0],
        [0x3021ff00, 0], [0x30200000, 1], [0x30210000], []
    ] {
        live.panic()
        #expect(packet(start, live) == 1)
        _ = pcm(live)
        if interruption.isEmpty { live.panic() }
        else { packet(interruption, live) }
        packet(end, live)
        #expect(live.send(0x90, 69, 127))
        #expect(peak(pcm(live)) > 0)
    }
    #expect(packet([0x30067f7f, 0x04010000], live) == 1)
    #expect(peak(pcm(live)) == 0)
    #expect(live.overruns == 0)
}

@Test func umpSysEx7BoundsLongSequencesAndRecoversOnANewStart() throws {
    let live = try configured()
    packet(start, live)
    for _ in 0..<342 { packet([0x30260000, 0], live) }
    packet(end, live)
    #expect(live.send(0x90, 69, 127))
    #expect(peak(pcm(live)) > 0)
    packet(start + end, live)
    #expect(peak(pcm(live)) == 0)
}

@Test func liveXGInsertsAndParametersMatchFileEventsAtExactFrames() throws {
    let bank = try Fixture.bank()
    let live = try configured(bank)
    let ref = try Synthesizer(soundFont: bank)
    let commands: [(Int, [UInt8])] = [
        (0, Wire.xgOn), (0, Wire.xg([3, 0, 0, 0x4a, 0])), (0, Wire.xg([3, 0, 12, 0])),
        (13, Wire.xg([3, 0, 2, 91])), (17, Wire.xg([3, 1, 0, 0x4b, 0])),
        (17, Wire.xg([3, 1, 12, 0])), (66, Wire.xg([2, 1, 0x40, 0x4c, 0])),
        (75, Wire.xg([2, 1, 0x5b, 0])), (99, Wire.xg([2, 1, 0x46, 0, 75])),
        (132, Wire.xg([3, 0, 12, 127])), (241, Wire.xg([3, 1, 12, 127]))
    ]
    var expected = [Float](), cursor = 0
    for (frame, bytes) in commands {
        if frame > cursor {
            if cursor == 0 {
                ref.send([0x90, 69, 121])
                #expect(live.send(0x90, 69, 121, at: clock(0)))
            }
            expected += ref.render(frames: frame - cursor)
            cursor = frame
        }
        ref.send(bytes)
        #expect(live.sendSystemExclusive(bytes, at: clock(frame)))
    }
    expected += ref.render(frames: 512 - cursor)
    let actual = pcm(live, 23, at: clock(0)) + pcm(live, 107, at: clock(23)) + pcm(live, 382, at: clock(130))
    #expect(peak(actual) > 0.01 && actual.elementsEqual(expected))
    #expect(live.overruns == 0)
}

@Test func liveXGChainKeepsTimestampedEditsAndLayerEndsAcrossBlockSizes() throws {
    let data = Fixture.sf2(zones: [
        .init(generators: [(16, 420), (33, -32768), (34, -32768), (53, 0)]),
        .init(generators: [(15, 130), (16, 230)] + Fixture.base + [(53, 1)])
    ])
    let bank = try Fixture.bank(data)
    let live = try configured(bank), ref = try Synthesizer(soundFont: bank)
    let setup = [Wire.xgOn, Wire.xg([3, 0, 0, 0x53, 0]), Wire.xg([3, 0, 12, 0]),
                 Wire.xg([3, 1, 0, 0x49, 0]), Wire.xg([3, 1, 12, 0]),
                 Wire.xg([2, 1, 0x40, 0x47, 0]), Wire.xg([2, 1, 0x5b, 0]),
                 Wire.xg([2, 1, 0x5c, 95]), Wire.xg([2, 1, 0x2e, 40])]
    for command in setup {
        try #require(live.sendSystemExclusive(command, at: clock(0)))
        ref.send(command)
    }
    let events: [(Int, [UInt8])] = [
        (3, [0x90, 69, 120]), (19, [0xb0, 93, 70]), (78, [0x90, 61, 89]),
        (132, [0xb0, 1, 97]), (441, Wire.xg([2, 1, 0x22, 12])),
        (992, [0x80, 69, 0]), (1032, Wire.xg([2, 1, 2, 35])),
        (2088, [0x80, 61, 0]), (3521, [0xb0, 91, 0])
    ]
    var expected = [Float]()
    var last = 0
    for (frame, bytes) in events {
        if bytes[0] == 0xf0 { try #require(live.sendSystemExclusive(bytes, at: clock(frame))) }
        else { try #require(live.send(bytes[0], bytes[1], bytes[2], at: clock(frame))) }
        expected += ref.render(frames: frame - last)
        ref.send(bytes)
        last = frame
    }
    let n = 12_199
    expected += ref.render(frames: n - last)
    var actual = [Float]()
    var frame = 0
    while frame < n {
        let size = min(n - frame, 1 + (frame % 113))
        actual += pcm(live, size, at: clock(frame))
        frame += size
    }
    #expect(peak(Array(actual.suffix(4000))) > 0.00001)
    #expect(actual.elementsEqual(expected))
    #expect(live.overruns == 0)
}

@Test func portamentoLiveMatchesTheSerialSynthAtUnalignedTimestamps() throws {
    let bank = try Fixture.bank().preparing([piano])
    for reset in [Wire.gsReset, Wire.xgOn] {
        let live = try LiveInstrument(prepared: bank, sampleRate: 48_000)
        let ref = try Synthesizer(soundFont: bank)
        let events: [(Int, [UInt8])] = [(0, reset), (0, [0xb0, 91, 0]), (0, [0xb0, 5, 72]),
            (0, [0x90, 69, 113]), (67, [0xb0, 84, 69]), (173, [0x90, 81, 11]), (251, [0x80, 69, 0]),
            (1_149, [0xb0, 84, 81]), (1_177, [0x90, 60, 90]), (2_011, [0x80, 60, 0])]
        var expected = [Float](), actual = [Float]()
        for (frame, data) in events {
            if frame * 2 > expected.count {
                expected += ref.render(frames: frame - expected.count / 2)
            }
            ref.send(data)
            if data[0] == 0xf0 { #expect(live.sendSystemExclusive(data, at: clock(frame))) }
            else { #expect(live.send(data[0], data[1], data[2], at: clock(frame))) }
        }
        expected += ref.render(frames: 3_072 - expected.count / 2)
        for frame in stride(from: 0, to: 3_072, by: 64) {
            actual += pcm(live, at: clock(frame))
        }
        #expect(actual == expected)
        #expect(peak(actual) > 0.01)
        #expect(live.overruns == 0)
    }
}

@Test func liveMasterVolumeMutesExactlyUntilTheNextEdit() throws {
    let bank = try Fixture.bank()
    let begin = 173, end = 501
    for mode in [Wire.xgOn, Wire.gsReset] {
        let live = try configured(bank)
        let ref = try Synthesizer(soundFont: bank)
        #expect(live.sendSystemExclusive(mode, at: clock(0)))
        #expect(live.send(0x90, 69, 103, at: clock(0)))
        // SysEx7 Complete, including an LSB that is nonzero when muted.
        #expect(packet([0x30067f7f, 0x04011100], live, at: clock(begin)) == 1)
        #expect(packet([0x30067f7f, 0x0401007f], live, at: clock(end)) == 1)
        let actual = pcm(live, 197, at: clock(0)) + pcm(live, 314, at: clock(197))
            + pcm(live, 209, at: clock(511))
        ref.send(mode + [0x90, 69, 103])
        let full = ref.render(frames: 720)
        #expect(peak(full) > 0)
        #expect(actual.prefix(2 * begin).elementsEqual(full.prefix(2 * begin)))
        #expect(actual[(2 * begin)..<(2 * end)].allSatisfy { $0 == 0 })
        #expect(actual.dropFirst(2 * end).elementsEqual(full.dropFirst(2 * end)))
        #expect(peak(Array(actual.dropFirst(2 * end))) > 0)
        #expect(live.overruns == 0)
    }
}

@Test func liveSensingUsesScheduledTimeEvenForFutureEvents() throws {
    let live = try configured()
    #expect(!live.send(0xfe, 1))
    #expect(!live.send(0xfe, 0, 1))
    #expect(!live.send(0xfd, 0))
    #expect(live.send(0x90, 81, 127, at: clock(28_900)))
    #expect(live.send(0xfe, 0, at: clock(14_400)))
    #expect(live.send(0x90, 69, 127, at: clock(0)))
    #expect(live.send(0xfe, 0, at: clock(0)))
    _ = pcm(live, 14_399, at: clock(0))
    let tail = pcm(live, 14_601, at: clock(14_399))
    #expect(peak(Array(tail[28_000..<28_802])) > 0)
    #expect(tail[28_802..<29_002].allSatisfy { $0 == 0 })
    #expect(peak(Array(tail.suffix(198))) > 0)
    _ = pcm(live, 14_400, at: clock(29_000))
    #expect(peak(pcm(live, 512, at: clock(43_400))) > 0)
    #expect(live.overruns == 0)
}

@Test func coreMIDISensingOnlyArmsSelectedGroupsAndAcceptsInterleavedClocks() throws {
    let live = try configured()
    #expect(packet([0x10fe0000, 0x11fe0001, 0x2190457f], live, group: 1) == 1)
    _ = pcm(live, 24_000)
    #expect(peak(pcm(live)) > 0)
    #expect(packet([0x11fe0000], live, group: 1) == 1)
    _ = pcm(live, 12_000)
    #expect(packet([0x11f80000], live, group: 1) == 0)
    _ = pcm(live, 13_000)
    #expect(peak(pcm(live)) > 0)
    _ = pcm(live, 1_400)
    #expect(peak(pcm(live)) == 0)
    #expect(live.overruns == 0)
}

@Test func coreMIDISensingDropsAnInterruptedDumpOnlyOnTheLostPort() throws {
    let live = try configured()
    #expect(packet(start, live, port: .a) == 1)
    #expect(packet([0x10fe0000], live, port: .a) == 1)
    #expect(packet(start, live, port: .b) == 1)
    _ = pcm(live, 14_401)
    #expect(packet(end, live, port: .a) == 1)
    #expect(live.send(0x90, 69, 127))
    #expect(peak(pcm(live, 256)) > 0)
    #expect(packet(end, live, port: .b) == 1)
    #expect(peak(pcm(live, 256)) == 0)
}

@Test func fixedLiveSensingAndPanicDoNotChangeThePreparedPreset() throws {
    let live = try LiveInstrument(soundFont: Fixture.bank(), preset: piano, sampleRate: 48_000)
    #expect(live.send(0x90, 69, 127))
    #expect(packet([0x10fe0000], live) == 1)
    _ = pcm(live, 14_400)
    #expect(peak(pcm(live)) == 0)
    #expect(live.send(0xfe, 0))
    _ = pcm(live)
    live.panic()
    #expect(live.send(0x90, 69, 127))
    _ = pcm(live, 14_400)
    #expect(peak(pcm(live, 512)) > 0)
}

@Test func coreMIDIClockSubmittedBeforeAnEarlierFEStillRenewsTheLink() throws {
    let live = try configured()
    #expect(packet([0x10f80000], live, at: clock(14_400)) == 0)
    #expect(packet([0x10fe0000, 0x2090457f], live, at: clock(0)) == 2)
    _ = pcm(live, 28_600, at: clock(0))
    let last = pcm(live, 400, at: clock(28_600))
    #expect(peak(Array(last.prefix(400))) > 0)
    #expect(last.suffix(400).allSatisfy { $0 == 0 })
}

@Test func vlBoardCompletesAnAssignmentAtTheFinalUMPTimestamp() throws {
    let bank = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 73, "Flute")]))
    let ready = try bank.preparing([piano, .init(bank: 0, program: 73)])
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000)
    let serial = try Synthesizer(soundFont: bank)
    // Two held notes on one part. Assign a single board in two SysEx7
    // packets. An early decision at the first packet changes frames 88…350.
    #expect(live.sendSystemExclusive(Wire.xgOn, at: clock(0)))
    #expect(live.send(0xb0, 0, 97, at: clock(0)))
    #expect(live.send(0xb0, 32, 113, at: clock(0)))
    #expect(live.send(0xc0, 73, 0, at: clock(0)))
    #expect(live.send(0x90, 57, 88, at: clock(0)))
    #expect(live.send(0x90, 69, 90, at: clock(55)))
    #expect(packet([0x30164310, 0x4c700000], live, at: clock(88)) == 1)
    #expect(packet([0x30310000, 0], live, at: clock(351)) == 1)
    #expect(live.send(0x90, 81, 94, at: clock(717)))
    #expect(live.sendSystemExclusive(Wire.xg([0x70, 0, 0, 127]), at: clock(1050)))
    #expect(live.send(0x80, 57, 0, at: clock(1060)))

    serial.send(Wire.xgOn + Wire.select(97, 113, 73) + [0x90, 57, 88])
    var expected = serial.render(frames: 55)
    serial.send([0x90, 69, 90])
    expected += serial.render(frames: 296)
    #expect(serial.activeVoices == 2)
    serial.send(Wire.xg([0x70, 0, 0, 0]))
    expected += serial.render(frames: 366)
    #expect(serial.activeVoices == 1)
    serial.send([0x90, 81, 94])
    expected += serial.render(frames: 333)
    #expect(serial.activeVoices == 1)
    serial.send(Wire.xg([0x70, 0, 0, 127]))
    expected += serial.render(frames: 10)
    serial.send([0x80, 57, 0])
    expected += serial.render(frames: 476)
    #expect(serial.activeVoices == 0)

    var result = [Float]()
    for start in stride(from: 0, to: 1536, by: 64) { result += pcm(live, at: clock(start)) }
    #expect(peak(result) > 0)
    #expect(result.elementsEqual(expected))
    #expect(live.overruns == 0)
}
@Test func vlMonoLiveReleaseTriggersAtTheTimestampAndHonorsTheDelayOption() throws {
    let gens: [Fixture.Generator] = [(33, -12000), (34, -32768), (35, -32768), (38, -7200), (54, 1)]
    let font = try Fixture.bank(Fixture.sf2(patches: [Fixture.piano, Wire.patch(0, 73, "Flute")],
                                             zones: [.init(generators: gens + [(53, 0)])]))
    let ready = try font.preparing([piano, .init(bank: 0, program: 73)])
    func play(_ trim: Bool, _ pedal: UInt8, _ end: [UInt8]) throws -> [Float] {
        let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, polyphony: 3, trimDefaultDelay: trim)
        #expect(live.sendSystemExclusive(Wire.xgOn, at: clock(0)))
        #expect(live.send(0xb0, 0, 97, at: clock(0)))
        #expect(live.send(0xb0, 32, 113, at: clock(0)))
        #expect(live.send(0xc0, 73, 0, at: clock(0)))
        #expect(live.send(0xb0, 126, 0, at: clock(0)))
        #expect(live.send(0xb0, 65, pedal, at: clock(0)))
        #expect(live.send(0xb0, 5, 32, at: clock(0)))
        #expect(live.send(0x90, 69, 86, at: clock(0)))
        #expect(live.send(0x90, 81, 117, at: clock(311)))
        #expect(live.send(end[0], end[1], end[2], at: clock(769)))
        var result = [Float]()
        for i in stride(from: 0, to: 2048, by: 64) { result += pcm(live, at: clock(i)) }
        #expect(live.overruns == 0)
        #expect(peak(Array(result.suffix(512))) > 0.01)
        return result
    }
    for trim in [false, true] {
        for pedal: UInt8 in [0, 127] {
            let replay = try play(trim, pedal, [0x90, 69, 86])
            #expect(try play(trim, pedal, [0x80, 81, 64]).elementsEqual(replay))
            #expect(try play(trim, pedal, [0x90, 81, 0]).elementsEqual(replay))
        }
    }
}
