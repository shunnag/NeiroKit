// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import NeiroKit
import Testing

// The reference has no live queue. It applies every message immediately
// and finishes rendering one span before it receives another control.
private final class TuningPair {
    let live: LiveInstrument
    let synth: Synthesizer
    var expected = [Float]()

    init(_ profile: MIDIProfile = .automatic, font: SoundFont? = nil) throws {
        let bank = try (font ?? Fixture.bank()).preparing([.init(bank: 0, program: 0), .init(bank: 0, program: 1)])
        let config = MIDIConfiguration(profile: profile)
        live = try LiveInstrument(prepared: bank, sampleRate: 48_000, configuration: config)
        synth = try Synthesizer(soundFont: bank, sampleRate: 48_000, configuration: config)
    }

    func time(_ frame: Int) -> UInt64 {
        AVAudioTime.hostTime(forSeconds: 2 + Double(frame) / 48_000)
    }

    var now: UInt64 { time(expected.count / 2) }

    func send(_ status: UInt8, _ a: UInt8, _ b: UInt8 = 0, _ port: MIDIPort = .a) {
        #expect(live.send(status, a, b, port: port, at: now))
        #expect(synth.sendChannelMessage(status, a, b, port: port))
    }

    func parameter(_ bytes: [UInt8]) {
        #expect(live.sendSystemExclusive(bytes, at: now))
        synth.send(bytes)
    }

    func edits(_ bytes: [UInt8], channel: UInt8 = 0, port: MIDIPort = .a) {
        for i in stride(from: 0, to: bytes.count, by: 2) {
            send(0xb0 | channel, bytes[i], bytes[i + 1], port)
        }
    }

    func advance(_ frames: Int) {
        expected += synth.render(frames: frames)
    }

    func check() {
        var output = [Float](repeating: .nan, count: expected.count)
        output.withUnsafeMutableBufferPointer { live.render(into: $0, at: time(0)) }
        #expect(peak(expected) > 0)
        #expect(output.elementsEqual(expected))
        #expect(live.overruns == 0)
    }
}

@Test func heldTuningPreservesFramesPortAndSelection() throws {
    for profile in MIDIProfile.allCases {
        let p = try TuningPair(profile)
        let c: UInt8 = profile == .mt32 ? 1 : 0
        p.send(0x90 | c, 60, 115)
        p.send(0x90 | c, 69, 91, .b)
        p.send(0xe0 | c, 17, 105)
        p.send(0xe0 | c, 85, 12, .b)
        p.advance(113)
        for i: UInt8 in 0..<8 {
            let port: MIDIPort = i % 2 == 0 ? .a : .b
            p.edits([1, 42, 101, 0, 100, 0, 6, i + 1, 38, 97, 96, 0, 97, 0,
                     100, 1, 6, i + 58, 38, 127, 96, 0, 100, 2, 6, i + 62], channel: c, port: port)
            p.advance(1 + Int(i))
            p.edits([97, 0, 96, 0, 101, 127, 100, 127, 6, 0, 38, 0], channel: c, port: port)
            p.advance(63)
        }
        p.advance(511)
        p.check()
    }
}

@Test func heldTuningStopsAtNotesPedalsNRPNAndPatchChanges() throws {
    let p = try TuningPair(.xg)
    p.send(0x90, 53, 105)
    p.advance(191)
    p.edits([101, 0, 100, 2, 6, 60, 38, 0, 64, 127])
    p.send(0x80, 53)
    p.edits([6, 65, 96, 0, 99, 1, 98, 32, 6, 32, 38, 0])
    p.send(0xc0, 1)
    p.send(0x90, 72, 113)
    p.edits([101, 0, 100, 1, 6, 68, 38, 12, 6, 66, 38, 93])
    p.advance(111)
    p.edits([38, 11, 97, 0, 64, 0, 6, 0, 38, 0])
    p.advance(1024)
    p.check()
}

@Test func heldTuningKeepsAssignedDataEntryOnLayeredParts() throws {
    let p = try TuningPair(.xg)
    p.parameter(Wire.xg([8, 1, 4, 0]))
    // First let both receivers accept ordinary RPNs. Installing AC1
    // below must disable batching for this input, including part 1.
    p.send(0x90, 52, 110)
    p.advance(95)
    p.edits([101, 0, 100, 1, 6, 68, 38, 90, 97, 0])
    p.advance(145)
    p.parameter(Wire.xg([8, 1, 0x59, 6]))
    p.parameter(Wire.xg([8, 1, 0x5a, 69]))
    p.send(0x90, 69, 121)
    p.advance(77)
    p.edits([101, 0, 100, 1, 6, 91, 38, 89, 100, 127, 6, 16, 38, 121])
    p.advance(81)
    p.parameter(Wire.xg([8, 1, 4, 1]))
    p.edits([100, 2, 6, 67, 38, 0])
    p.advance(259)
    p.check()
}

@Test func heldTuningRetainsWheelDepthAndPedalAssignmentsDuringLiveEdits() throws {
    for profile: MIDIProfile in [.xg, .sc88Pro] {
        let p = try TuningPair(profile)
        if profile == .xg {
            p.parameter(Wire.xg([8, 0, 0x22, 32]))
            p.parameter(Wire.xg([8, 0, 0x59, 64]))
            p.parameter(Wire.xg([8, 0, 0x5a, 69]))
        } else {
            p.parameter(Wire.gs([0x40, 0x21, 3, 73]))
            p.parameter(Wire.gs([0x40, 0x11, 0x1f, 64]))
            p.parameter(Wire.gs([0x40, 0x21, 0x40, 59]))
        }
        p.edits([1, 96, 64, 127])
        p.send(0xe0, 0, 96)
        for key: UInt8 in 56...68 { p.send(0x90, key, 102) }
        p.advance(6_143)
        for i: UInt8 in 0..<8 {
            p.edits([101, 0, 100, 0, 6, i + 2, 38, 41, 100, 1, 6, 68, 38, 11,
                     100, 2, 6, 62, 100, 0, 6, 4, 38, 97, 100, 1, 6, 63, 38, 82,
                     100, 2, 6, 65, 101, 127, 100, 127])
            p.send(0x91, i + 60, 112)
            p.advance(113)
            p.edits([64, i % 2 == 0 ? 0 : 127, 1, i * 13])
            p.advance(17)
        }
        p.advance(2_048)
        p.check()
    }
}

@Test func heldTuningKeepsCustomSF2SourcesAfterRPNNull() throws {
    // A custom route can read a controller that is stored immediately
    // but does not force a voice update by itself. The first valid RPN
    // must see the same previous CC state as an unqueued synthesizer.
    // Include nonstandard routes (bank, selector and Data Entry CCs) so
    // the optimization also preserves behavior for existing custom banks.
    for cc: UInt8 in [0, 5, 32, 65, 84] {
        let route = [Int(cc) | 128, 48, 600, 0, 0]
        let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: [route])
        let p = try TuningPair(font: Fixture.bank(Fixture.sf2(zones: [zone])))
        p.send(0x90, 69, 112)
        p.advance(143)
        p.edits([cc, 119, 101, 0, 100, 1, 6, 65, 38, 71])
        p.advance(257)
        p.check()
    }
    // Include a constant tuning destination and a velocity-dependent
    // one. Both must survive a pitch-only RPN update on a held note.
    for route in [[0x0000, 52, 61, 0, 0], [0x0002, 51, -5, 0, 0],
                  [0x00e4, 48, 300, 0, 0], [0x0002, 17, 460, 0x01e5, 0],
                  [0x0086, 48, 300, 0, 0], [0x0010, 17, 460, 0x00a6, 0]] {
        let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: [route])
        let donor = try Fixture.bank(Fixture.sf2(zones: [zone]))
        let imported = try Fixture.bank().importing([.init(bank: 0, program: 0)], from: donor)
        for bank in [donor, imported] {
            let p = try TuningPair(font: bank)
            p.send(0x90, 69, 109)
            p.advance(77)
            // Null selection and the ignored Data Entry are visible to
            // subsequent notes, but cannot retroactively change this one.
            p.edits([101, 0, 100, 0, 6, 12, 38, 87, 100, 127, 101, 127, 6, 99, 38, 0])
            p.advance(269)
            p.send(0x90, 62, 85)
            p.advance(320)
            p.check()
        }
    }
}

@Test func heldTuningUnpacksEveryMIDI2EditBeforeTheNextNote() throws {
    for profile in [MIDIProfile.gm, .sc88Pro, .xg, .xgLite] {
        let p = try TuningPair(profile)
        p.send(0x90, 60, 97)
        p.send(0xe0, 0, 111)
        p.advance(299)
        for step: UInt8 in 0..<4 {
            var words: [UInt32] = []
            for i: UInt8 in 0..<23 {
                let key = i % 3, high: UInt8 = (key == 0 ? 2 : 60) + (i + step) % 9
                let low = i * 3 + step
                let m = MIDI2RegisteredControl(4, 0, 0, key, (UInt32(high) << 25) | (UInt32(low) << 18))
                words.append(contentsOf: [m.word0, m.word1])
                p.synth.send([0xb0, 101, 0, 100, key, 6, high, 38, low])
            }
            let note = MIDI2NoteOn(4, 0, 69 + step, 0, 0, 0xdfff)
            words.append(contentsOf: [note.word0, note.word1])
            p.synth.send([0x90, 69 + step, 111])
            var list = MIDIEventList()
            let n = withUnsafeMutablePointer(to: &list) {
                let cursor = MIDIEventListInit($0, ._2_0)
                _ = MIDIEventListAdd($0, MemoryLayout<MIDIEventList>.size, cursor, p.now, words.count, words)
                return p.live.receiveTranslatingMIDI2($0, group: 4)
            }
            #expect(n == 24)
            p.advance(19 + Int(step))
        }
        p.advance(500)
        p.check()
    }
}

@Test func heldTuningAtCapacityAndWithOutOfOrderTimestamps() throws {
    for heap in [false, true] {
        let p = try TuningPair()
        // Prequeue a future Note Off to force the heap in the second pass.
        if heap { #expect(p.live.send(0x80, 69, at: p.time(377))) }
        p.send(0x90, 69, 113)
        p.advance(119)
        p.edits([101, 0, 100, 1, 6, 65, 38, 127])
        for _ in 0..<1_018 { p.send(0xb0, 96) }
        p.advance(258)
        if heap { #expect(p.synth.sendChannelMessage(0x80, 69)) }
        else { p.send(0x80, 69) }
        p.advance(600)
        p.check()
    }
}
