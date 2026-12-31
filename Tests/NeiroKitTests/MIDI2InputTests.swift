// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Foundation
import NeiroKit
import Testing

private func timestamp(_ frame: Int) -> UInt64 {
    AVAudioTime.hostTime(forSeconds: 3 + Double(frame) / 48_000)
}

private func readyInstrument() throws -> LiveInstrument {
    let bank = try Fixture.bank().preparing([.init(bank: 0, program: 0), .init(bank: 0, program: 1)])
    return try LiveInstrument(prepared: bank, sampleRate: 48_000)
}

private func sound(_ live: LiveInstrument, _ frames: Int, from frame: Int = 0) -> [Float] {
    var pcm = [Float](repeating: .nan, count: 2 * frames)
    pcm.withUnsafeMutableBufferPointer { live.render(into: $0, at: timestamp(frame)) }
    return pcm
}

private func packet(_ messages: [MIDIMessage_64]) -> [UInt32] {
    messages.flatMap { [$0.word0, $0.word1] }
}

private func receive(_ live: LiveInstrument, _ packets: [(Int, [UInt32])],
                     port: MIDIPort = .a, group: UInt8? = nil, proto: MIDIProtocolID = ._2_0) -> Int {
    // Reserve room for one timestamp and count per packet.
    precondition(packets.reduce(0) { $0 + 3 + $1.1.count } <= 64)
    var storage = MIDIEventList()
    return withUnsafeMutablePointer(to: &storage) { list in
        var cursor = MIDIEventListInit(list, proto)
        for (frame, words) in packets {
            cursor = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, cursor,
                                      timestamp(frame), words.count, words)
        }
        return live.receiveTranslatingMIDI2(list, port: port, group: group)
    }
}

@Test func midi2PacketsUseOriginalHostTimesGroupsAndPorts() throws {
    let live = try readyInstrument(), ref = try readyInstrument()
    let on = MIDI2NoteOn(15, 3, 72, 0, 0, 0xdfff)
    let wrong = MIDI2NoteOn(14, 3, 48, 0, 0, 0xffff)
    let off = MIDI2NoteOff(15, 3, 72, 0, 0, 0xa231)
    #expect(receive(live, [(63, packet([on]))], group: 16) == 0)
    #expect(receive(live, [(257, packet([off]))], port: .b, group: 15) == 1)
    let start = packet([wrong, MIDI2ProgramChange(15, 3, true, 1, 0, 0), on])
    let expression = packet([MIDI2ControlChange(15, 3, 11, 0x99ff_ffff), MIDI2PitchBend(15, 3, 0x9087_ffff),
                             MIDI2ChannelPressure(15, 3, 0x8fff_ffff), MIDI2PolyPressure(15, 3, 72, 0xc1ff_ffff)])
    #expect(receive(live, [(63, start), (128, expression)], port: .b, group: 15) == 6)
    #expect(receive(live, [(63, [0x2390_407b])], proto: ._1_0) == 1)
    for (frame, messages): (Int, [[UInt8]]) in [
        (63, [[0xb3, 0, 0], [0xb3, 32, 0], [0xc3, 1, 0], [0x93, 72, 111]]),
        (128, [[0xb3, 11, 76], [0xe3, 33, 72], [0xd3, 71, 0], [0xa3, 72, 96]]),
        (257, [[0x83, 72, 81]])
    ] {
        for m in messages { #expect(ref.send(m[0], m[1], m[2], port: .b, at: timestamp(frame))) }
    }
    #expect(ref.send(0x90, 64, 123, at: timestamp(63)))
    var pos = 0
    var sawSignal = false
    for n in [31, 32, 1, 64, 127, 2, 700] {
        let pcm = sound(live, n, from: pos)
        #expect(pcm == sound(ref, n, from: pos))
        if pos < 63 { #expect(peak(pcm) == 0) }
        if peak(pcm) > 0 { sawSignal = true }
        pos += n
    }
    #expect(sawSignal && live.overruns == 0)
}

@Test func midi2LowVelocityNoteOnIsNeverAnImplicitRelease() throws {
    for velocity: UInt16 in [0, 1, 511, 512, 1023, 1024, 32768, 65535] {
        let live = try readyInstrument(), ref = try readyInstrument()
        let message = MIDI2NoteOn(0, 0, 69, 3, 0x2810, velocity)
        #expect(receive(live, [(0, packet([message]))]) == 1)
        #expect(ref.send(0x90, 69, UInt8(max(1, velocity / 512))))
        let result = sound(live, 768)
        #expect(peak(result) > 0)
        #expect(result == sound(ref, 768))
    }
}

@Test func midi2SelectsTheBankBeforeTheProgramAndKeepsItWhenNotSpecified() throws {
    let shifted = (0...1).map { index in
        Fixture.Patch(name: "Bank Eight", bank: 8, program: index,
                      zones: [.init(generators: [(51, 7 + index), (41, 0)])])
    }
    let data = Fixture.sf2(patches: [Fixture.piano, Fixture.high] + shifted)
    let bank = try Fixture.bank(data).preparing([.init(bank: 0, program: 0), .init(bank: 0, program: 1),
                                                  .init(bank: 8, program: 0), .init(bank: 8, program: 1)])
    let live = try LiveInstrument(prepared: bank, sampleRate: 48_000)
    let ref = try LiveInstrument(prepared: bank, sampleRate: 48_000)
    for pc: UInt8 in [0, 1] {
        let messages = packet([MIDI2ProgramChange(7, 0, pc == 0, pc, pc == 0 ? 8 : 0, 0),
                               MIDI2NoteOn(7, 0, 69, 0, 0, 0xffff)])
        #expect(receive(live, [(Int(pc) * 4096, messages)]) == 2)
        if pc == 0 {
            #expect(ref.send(0xb0, 0, 8))
            #expect(ref.send(0xb0, 32, 0))
        }
        #expect(ref.send(0xc0, pc))
        #expect(ref.send(0x90, 69, 127))
        let pcm = sound(live, 4096, from: Int(pc) * 4096)
        #expect(pcm == sound(ref, 4096, from: Int(pc) * 4096))
        #expect(abs(frequency(pcm, rate: 48_000) - 440 * exp2(Double(7 + pc) / 12)) < 4)
        #expect(live.send(0xb0, 120, 0))
        #expect(ref.send(0xb0, 120, 0))
    }
}

@Test func midi2AbsoluteControllersMatchTheFourMessageSequences() throws {
    let live = try readyInstrument(), ref = try readyInstrument()
    let changes = packet([MIDI2RegisteredControl(0, 0, 0, 0, 0x1864_0000),
                          MIDI2AssignableControl(0, 0, 1, 32, 0x4dff_ffff),
                          MIDI2PitchBend(0, 0, 0xc000_0000), MIDI2NoteOn(0, 0, 69, 0, 0, 0xffff)])
    #expect(receive(live, [(0, changes)]) == 4)
    for (cc, value): (UInt8, UInt8) in [(101, 0), (100, 0), (6, 12), (38, 25),
                                         (99, 1), (98, 32), (6, 38), (38, 127)] {
        #expect(ref.send(0xb0, cc, value))
    }
    #expect(ref.send(0xe0, 0, 96))
    #expect(ref.send(0x90, 69, 127))
    let pcm = sound(live, 4096)
    #expect(peak(pcm) > 0)
    #expect(pcm == sound(ref, 4096))
}

@Test func midi2BendRangeUsesTheActiveReceiverForFractionalValues() throws {
    let bank = try Fixture.bank().preparing([.init(bank: 0, program: 0)])
    for profile: MIDIProfile in [.gm, .sc88Pro, .xg, .xgLite] {
        let live = try LiveInstrument(prepared: bank, sampleRate: 48_000, configuration: .init(profile: profile))
        // The upper 14 bits contain zero semitones and 50 cents.
        let changes = packet([MIDI2RegisteredControl(0, 0, 0, 0, 50 << 18),
                              MIDI2PitchBend(0, 0, .max), MIDI2NoteOn(0, 0, 69, 0, 0, .max)])
        #expect(receive(live, [(0, changes)]) == 3)
        let hz = frequency(sound(live, 8192), rate: 48_000)
        #expect(abs(hz - (profile == .gm ? 452.893 : 440)) < 1)
        #expect(live.overruns == 0)
    }
}

@Test func midi2SkipsUnsupportedMessagesWithoutPlayingContinuationWords() throws {
    let live = try readyInstrument()
    let invalid: [UInt32] = [
        0x4000_0000, 0x4090_457f, 0x4010_0000, 0x2090_457f,
        0x4040_0000, 0x4090_457f, 0x4050_0000, 0x4090_457f,
        0x4060_0000, 0x4090_457f, 0x40f0_0000, 0x4090_457f,
        0x5000_0000, 0x4090_457f, 0xffff_0000, 0x2090_457f,
        0x2090_457f, 0x4090_4500
    ]
    #expect(receive(live, [(0, invalid)]) == 0)
    let ignored = [0, 6, 32, 38, 98, 99, 100, 101].map { MIDI2ControlChange(0, 0, UInt8($0), .max) }
    #expect(receive(live, [(0, packet(ignored))]) == 0)
    #expect(peak(sound(live, 256)) == 0)
    #expect(receive(live, [(256, packet([MIDI2NoteOn(0, 0, 69, 0, 0, 0xffff)]))]) == 1)
    #expect(peak(sound(live, 128, from: 256)) > 0)
}

@Test func midi2SysEx7RetainsTheGroupAcrossStreamPacketsAndClocks() throws {
    let live = try readyInstrument()
    let start: [UInt32] = [0x3212_7f7f, 0]
    let end: [UInt32] = [0x3234_0401, 0]
    let note = packet([MIDI2NoteOn(2, 0, 69, 0, 0, 0xffff)])
    let stream: [UInt32] = [0xf200_0000, 0x4290_4500, 0xffff_0000, 0]
    for proto: MIDIProtocolID in [._1_0, ._2_0] {
        live.panic()
        #expect(receive(live, [(0, start), (5, stream + [0x12f8_0000]), (10, end)], proto: proto) == 2)
        #expect(receive(live, [(11, note)]) == 1)
        #expect(peak(sound(live, 128)) == 0)
    }
    live.panic()
    #expect(receive(live, [(0, start), (5, [0x42b0_0700, 0xffff_ffff]), (10, end), (11, note)]) == 4)
    #expect(peak(sound(live, 128)) > 0)
}

@Test func midi2ProgramAndParameterChangesUseOnlyOneSlot() throws {
    let program = MIDI2ProgramChange(9, 0, true, 1, 0, 0)
    let parameter = MIDI2RegisteredControl(9, 0, 0, 0, 0x1864_0000)
    for (message, banked) in [(program, true), (parameter, false)] {
        for n in 0...1 {
            let live = try readyInstrument(), ref = try readyInstrument()
            // One free slot at the end of the ring, or none at all.
            for _ in 0..<(1024 - n) { try #require(live.send(0x80, 41, 0)) }
            let result = receive(live, [(0, packet([message]))])
            #expect(result == (n == 1 ? 1 : 0))
            #expect(live.overruns == (n == 1 ? 0 : 1))
            if n == 1 {
                if banked { #expect(ref.send(0xc0, 1)) }
                else {
                    for (cc, value): (UInt8, UInt8) in [(101, 0), (100, 0), (6, 12), (38, 25)] {
                        #expect(ref.send(0xb0, cc, value))
                    }
                }
            } else { ref.panic() }
            _ = sound(live, 1)
            _ = sound(ref, 1)
            for input in [live, ref] {
                #expect(input.send(0xe0, 127, 127))
                #expect(input.send(0x90, 69, 127))
            }
            let resultPCM = sound(live, 1024)
            #expect(peak(resultPCM) > 0)
            #expect(resultPCM == sound(ref, 1024))
        }
    }
}

@Test func midi2BankedProgramsCannotReplaceTheFixedPresetOrSurvivePanic() throws {
    let selected = SoundFontAddress(bank: 0, program: 1)
    let ready = try Fixture.bank().preparing([.init(bank: 0, program: 0), selected])
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: selected)
    let other = MIDI2ProgramChange(9, 0, true, 0, 0, 0)
    let note = MIDI2NoteOn(9, 0, 69, 0, 0, 0xffff)
    #expect(receive(live, [(0, packet([other, note])), (6400, packet([note]))], port: .b) == 3)
    let pcm = sound(live, 4800)
    #expect(abs(frequency(pcm, rate: 48_000) - 880) < 2)
    live.panic()
    #expect(peak(sound(live, 4800, from: 4800)) == 0)
    #expect(live.overruns == 0)
}

@Test func midi2ConcurrentProgramAndParameterEditsRetainPortsAndOrder() throws {
    let live = try readyInstrument(), ref = try readyInstrument()
    // Each producer owns one channel. Send the future edits first, then
    // trigger the keys in a deterministic order after the last edit.
    let changes = 64
    for pass in 0..<3 {
        live.panic()
        ref.panic()
        DispatchQueue.concurrentPerform(iterations: 8) { part in
            let group = UInt8(2 * part), channel = UInt8(part % 4)
            for i in (0..<changes).reversed() {
                let n = UInt8((pass + i + part) % 12 + 1)
                let patch = MIDI2ProgramChange(group, channel, true, n & 1, 0, 0)
                let bend = MIDI2RegisteredControl(group, channel, 0, 0, UInt32(n) << 25)
                let count = receive(live, [(i, packet([patch, bend]))],
                                    port: part < 4 ? .a : .b, group: group)
                #expect(count == 2)
            }
        }
        #expect(live.overruns == 0)
        #expect(peak(sound(live, changes)) == 0)
        for part in 0..<8 {
            let channel = UInt8(part % 4), port: MIDIPort = part < 4 ? .a : .b
            let n = UInt8((pass + changes - 1 + part) % 12 + 1)
            #expect(ref.send(0xc0 | channel, n & 1, port: port))
            for (cc, value): (UInt8, UInt8) in [(101, 0), (100, 0), (6, n), (38, 0)] {
                #expect(ref.send(0xb0 | channel, cc, value, port: port))
            }
        }
        #expect(peak(sound(ref, changes)) == 0)
        for part in 0..<8 {
            let channel = UInt8(part % 4), port: MIDIPort = part < 4 ? .a : .b
            for s in [live, ref] {
                #expect(s.send(0xe0 | channel, 0, 96, port: port))
                #expect(s.send(0x90 | channel, UInt8(58 + part), UInt8(85 + part), port: port))
            }
        }
        let result = sound(live, 1024, from: changes)
        #expect(peak(result) > 0 && live.overruns == 0)
        #expect(result == sound(ref, 1024, from: changes))
    }
}

@Test func simultaneousChannelPacketsKeepTheAcceptedPrefixOnOverflowAndRecover() throws {
    for midi2 in [false, true] {
        let proto: MIDIProtocolID = midi2 ? ._2_0 : ._1_0
        let chords = (60..<68).flatMap { key -> [UInt32] in
            if midi2 { return packet([MIDI2NoteOn(0, 0, UInt8(key), 0, 0, 0xffff)]) }
            return [0x2090_007f | (UInt32(key) << 8)]
        }
        for free in 0...9 {
            let live = try readyInstrument()
            for _ in 0..<(1024 - free) { try #require(live.send(0xb0, 11, 127)) }
            #expect(receive(live, [(63, chords)], proto: proto) == min(free, 8))
            #expect(live.overruns == UInt64(max(0, 8 - free)))
            let first = sound(live, 256)
            #expect((peak(first) > 0) == (free >= 8))
            live.panic()
            #expect(receive(live, [(319, chords)], proto: proto) == 8)
            #expect(peak(sound(live, 63, from: 256)) == 0)
            #expect(peak(sound(live, 128, from: 319)) > 0)
            #expect(live.overruns == UInt64(max(0, 8 - free)))
        }
    }
}

@Test func channelPacketsCrossTheRingAndRetainNoteOrderAtTheBlockEdge() throws {
    for midi2 in [false, true] {
        let live = try readyInstrument(), ref = try readyInstrument()
        let proto: MIDIProtocolID = midi2 ? ._2_0 : ._1_0
        // The future release is in the queue before the wrapped chord.
        for _ in 0..<1020 { try #require(live.send(0xb2, 11, 127)) }
        _ = sound(live, 1)
        _ = sound(ref, 1)
        for instrument in [live, ref] { #expect(instrument.send(0x80, 60, 63, port: .b, at: timestamp(320))) }
        let single: [[UInt8]] = [
            [0xc0, 1, 0], [0x90, 60, 120], [0x90, 67, 90], [0xb0, 11, 107],
            [0x80, 67, 49], [0x90, 67, 87], [0x90, 70, midi2 ? 1 : 0], [0x90, 72, 100]
        ]
        var words = [UInt32]()
        for (index, m) in single.enumerated() {
            // An unselected group must not consume a ticket.
            if index == 3 { words += midi2 ? [0x4e90_4500, 0xffff_0000] : [0x2e90_457f] }
            if midi2 {
                let header = 0x4f00_0000 | (UInt32(m[0]) << 16)
                if m[0] == 0xc0 { words += [header, UInt32(m[1]) << 24] }
                else { words += [header | (UInt32(m[1]) << 8), m[1] == 70 ? 0 : UInt32(m[2]) << 25] }
            } else {
                let header = 0x2f00_0000 | (UInt32(m[0]) << 16)
                words.append(header | (UInt32(m[1]) << 8) | UInt32(m[2]))
            }
            #expect(ref.send(m[0], m[1], m[2], port: .b, at: timestamp(64)))
        }
        #expect(receive(live, [(64, words)], port: .b, group: 15, proto: proto) == single.count)
        var offset = 1
        var heard = false
        for frames in [63, 1, 32, 128, 95, 1, 257] {
            let samples = sound(live, frames, from: offset)
            #expect(samples == sound(ref, frames, from: offset))
            if offset == 1 { #expect(peak(samples) == 0) }
            heard = heard || peak(samples) > 0
            offset += frames
        }
        #expect(heard && live.overruns == 0)
    }
}

@Test func invalidChannelMessageInAPacketStillInterruptsSysExOnItsOwnGroup() throws {
    for midi2 in [false, true] {
        for sameGroup in [false, true] {
            let live = try readyInstrument()
            let proto: MIDIProtocolID = midi2 ? ._2_0 : ._1_0
            // Master Volume zero in two SysEx7 fragments on group 3.
            let start: [UInt32] = [0x3314_7f7f, 0x0401_0000]
            let end: [UInt32] = [0x3332_0000, 0x0000_0000]
            let group: UInt32 = sameGroup ? 3 : 4
            let invalid: [UInt32] = midi2 ? [0x4050_0000 | (group << 24), 0x4390_457f]
                                          : [0x2090_80ff | (group << 24)]
            // Both valid controls use a third group, leaving group 3 untouched.
            let valid: [UInt32] = midi2 ? [0x45b0_0b00, 0xfe00_0000] : [0x25b0_0b7f]
            #expect(receive(live, [(1, start), (2, valid + invalid + valid), (3, end)], proto: proto) == 4)
            #expect(live.send(0x90, 69, 127, at: timestamp(4)))
            #expect((peak(sound(live, 256)) > 0) == sameGroup)
            #expect(live.overruns == 0)
        }
    }
}

@Test func xgReceptionUsesTheConnectionAtTheMIDI2ControllerTimestamp() throws {
    func play(_ frame: Int?, midi2: Bool) throws -> [Float] {
        let live = try readyInstrument()
        #expect(live.sendSystemExclusive(Wire.xgOn, at: timestamp(0)))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x40, 6, 0]), at: timestamp(1)))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x42, 0, 100]), at: timestamp(2)))
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x44, 0, 100]), at: timestamp(3)))
        // Publish the connection change first. An earlier controller must
        // still see Insertion. One at the same frame observes the new bus.
        #expect(live.sendSystemExclusive(Wire.xg([2, 1, 0x5a, 1]), at: timestamp(63)))
        if let frame {
            if midi2 {
                let cc = packet([MIDI2ControlChange(2, 0, 94, UInt32.max)])
                #expect(receive(live, [(frame, cc)], port: .b, group: 2) == 1)
            } else {
                #expect(live.send(0xb0, 94, 127, port: .b, at: timestamp(frame)))
            }
        }
        #expect(live.send(0xb0, 91, 0, port: .b, at: timestamp(64)))
        #expect(live.send(0x90, 69, 110, port: .b, at: timestamp(65)))
        return sound(live, 63) + sound(live, 961, from: 63)
    }
    let dry = try play(nil, midi2: false)
    let wet = try play(63, midi2: false)
    #expect(dry != wet)
    #expect(try play(62, midi2: true) == dry)
    #expect(try play(63, midi2: true) == wet)
}

@Test func pedalUpdatesInMIDI2PacketsRespectEveryNoteBoundary() throws {
    let bank = try Fixture.bank().preparing([.init(bank: 0, program: 0)])
    let live = try LiveInstrument(prepared: bank, sampleRate: 48_000, configuration: .init(profile: .xg))
    let ref = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    var position = 0
    var expected = [Float]()
    func group(_ frames: Int, _ messages: [(UInt8, UInt8, UInt8)]) {
        let words = packet(messages.map { status, a, b in
            switch status {
            case 0xb0: MIDI2ControlChange(5, 0, a, UInt32(b) << 25)
            case 0x90: MIDI2NoteOn(5, 0, a, 0, 0, UInt16(b) << 9)
            default: MIDI2NoteOff(5, 0, a, 0, 0, 0)
            }
        })
        #expect(receive(live, [(position, words)], port: .a, group: 5) == messages.count)
        for (status, a, b) in messages { #expect(ref.sendChannelMessage(status, a, b)) }
        #expect(ref.sendChannelMessage(0xb0, 80, 0))
        expected += ref.render(frames: frames)
        position += frames
    }
    group(101, [(0x90, 69, 112)])
    group(97, [(0xb0, 66, 127), (0x90, 72, 94), (0xb0, 64, 127)])
    group(161, [(0x80, 69, 0), (0x80, 72, 0), (0xb0, 71, 88), (0xb0, 74, 37), (0xb0, 11, 113)])
    group(257, [(0xb0, 64, 0), (0x90, 70, 91), (0xb0, 67, 127)])
    group(163, [(0xb0, 66, 0), (0xb0, 67, 0), (0x80, 70, 0)])
    let actual = sound(live, 197) + sound(live, position - 197, from: 197)
    #expect(actual.elementsEqual(expected) { $0.bitPattern == $1.bitPattern })
    #expect(live.overruns == 0)
}

@Test func gm2SystemOnAndMIDI2BankSelectShareTheAttackFrame() throws {
    let source = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(15489, 0, "Packed", high: true)
    ]))
    let bank = try source.preparing([.init(bank: 0, program: 0), .init(bank: 15489, program: 0)])
    for lsb in UInt8(1)...3 {
        let live = try LiveInstrument(prepared: bank, sampleRate: 48_000)
        let ref = try LiveInstrument(prepared: bank, sampleRate: 48_000, configuration: .init(profile: .gm2))
        let on: [UInt32] = [0x37047e7f, 0x09030000]
        let keys = packet([MIDI2ProgramChange(7, 0, true, 0, 121, lsb),
                           MIDI2NoteOn(7, 0, 69, 0, 0, 0xffff)])
        #expect(receive(live, [(19, on + keys)], port: .b, group: 7) == 3)
        #expect(ref.send(0xb0, 0, 121, port: .b, at: timestamp(19)))
        #expect(ref.send(0xb0, 32, lsb, port: .b, at: timestamp(19)))
        #expect(ref.send(0xc0, 0, port: .b, at: timestamp(19)))
        #expect(ref.send(0x90, 69, 127, port: .b, at: timestamp(19)))
        let block = sound(live, 64)
        #expect(block == sound(ref, 64))
        #expect(block.prefix(38).allSatisfy { $0 == 0 })
        #expect(block.dropFirst(38).contains { $0 != 0 })
        let pcm = sound(live, 4096, from: 64)
        #expect(pcm == sound(ref, 4096, from: 64))
        #expect(abs(frequency(pcm, rate: 48_000) - (lsb == 1 ? 880 : 440)) < 4)
        #expect(live.overruns == 0)
    }
}
