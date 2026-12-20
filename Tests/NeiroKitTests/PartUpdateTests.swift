// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
import NeiroKit
import Testing

// Compare live batches with immediate dispatch on a separate synthesizer.
// The two ports share channel numbers and reuse slots after stealing,
// all-sound-off, release, and a complete reset.
@Test func batchedUpdatesOnBothPortsMatchImmediateMessages() throws {
    let address = SoundFontAddress(bank: 0, program: 0)
    let bank = try Fixture.bank(Fixture.sf2(depth: 24)).preparing([address])
    for n in [7, 64, 65, 129, 1024] {
        let live = try LiveInstrument(prepared: bank, sampleRate: 48_000, polyphony: n, fixedPreset: address)
        let reference = try Synthesizer(soundFont: bank, polyphony: n)
        func reset() {
            live.panic()
            reference.reset()
            for port in MIDIPort.allCases {
                for channel in 0..<16 {
                    let selected = reference.select(bank: 0, program: 0, channel: UInt8(channel), port: port)
                    #expect(selected)
                }
            }
        }
        func send(_ p: Int, _ status: UInt8, _ a: UInt8, _ b: UInt8) {
            let port: MIDIPort = p < 16 ? .a : .b
            let byte = status | UInt8(p & 15)
            #expect(live.send(byte, a, b, port: port))
            reference.send([byte, a, b], port: port)
        }
        func compare(_ frames: Int) {
            var pcm = [Float](repeating: .nan, count: 2 * frames)
            pcm.withUnsafeMutableBufferPointer { live.render(into: $0) }
            let serial = reference.render(frames: frames)
            #expect(pcm.elementsEqual(serial) { $0.bitPattern == $1.bitPattern })
            #expect(live.overruns == 0)
        }
        reset()
        for cycle in 0..<4 {
            for p in 0..<32 {
                send(p, 0xb0, 91, 0)
                send(p, 0xb0, 93, 0)
                for k in 0...cycle { send(p, 0x90, UInt8(48 + k), UInt8(68 + p)) }
            }
            compare(93)
            #expect(reference.activeVoices > 0)
            // Repeated updates to a single part must preserve several
            // fields, independently of the other 31 parts.
            for p in (0..<32).reversed() {
                send(p, 0xb0, 10, UInt8(p * 4))
                send(p, 0xe0, UInt8(p + cycle), UInt8(p + 51))
                send(p, 0xb0, 11, UInt8(127 - p))
            }
            compare(49)
            for p in 0..<32 {
                send(p, 0xb0, p.isMultiple(of: 2) ? 64 : 66, 127)
                send(p, 0x80, 48, 0)
            }
            compare(17)
            for p in 0..<32 {
                send(p, 0xb0, 7, UInt8(74 + p))
                if p.isMultiple(of: 3) { send(p, 0xb0, 120, 0) }
            }
            compare(113)
            for p in (0..<32).reversed() {
                send(p, 0xb0, p.isMultiple(of: 2) ? 121 : 123, 0)
                send(p, 0xb0, 66, 0)
            }
            compare(773)
            if cycle == 1 { reset() }
        }
    }
}

@Test func sustainAndExpressionStayWithTheirPartAfterSlotReuse() throws {
    let font = try Fixture.bank()
    let s = try Synthesizer(soundFont: font, polyphony: 65)
    // Fill the first 64 slots on A, then hold a note on B past
    // the end of the first index word. Both use channel 16.
    for port in MIDIPort.allCases { s.send([0xbf, 91, 0, 93, 0], port: port) }
    for k in 0..<64 { s.send([0x9f, UInt8(k + 32), 87]) }
    s.send([0x9f, 69, 87, 0xbf, 64, 127, 0x8f, 69, 0], port: .b)
    #expect(s.activeVoices == 65)
    s.send([0xbf, 120, 0])
    #expect(s.activeVoices == 1)
    #expect(peak(s.render(frames: 1024)) > 0)
    // Reuse an A slot on B. Muting A and lifting its pedal must
    // leave both B notes intact.
    s.send([0x9f, 72, 97], port: .b)
    s.send([0xbf, 11, 0, 64, 0])
    #expect(peak(s.render(frames: 1024)) > 0)
    #expect(s.activeVoices == 2)
    s.send([0xbf, 11, 0], port: .b)
    #expect(peak(s.render(frames: 256)) == 0)
    s.send([0xbf, 11, 127, 64, 0], port: .b)
    #expect(peak(s.render(frames: 1024)) > 0)
    #expect(s.activeVoices == 1)
    s.send([0xbf, 123, 0], port: .b)
    _ = s.render(frames: 1024)
    #expect(s.activeVoices == 0)
}

// A frees the first 64 slots on the last frame of a block. On the next
// frame B reuses an A slot while its first note still occupies slot 64.
// Compare against playing B alone, with neither stealing nor slot reuse.
@Test func portUpdatesFollowSlotReuseAcrossFractionalTimestamps() throws {
    let key = SoundFontAddress(bank: 0, program: 0)
    let bank = try Fixture.bank(Fixture.sf2(depth: 24)).preparing([key])
    for rate in [44_100, 48_000, 96_000] {
        let live = try LiveInstrument(prepared: bank, sampleRate: Double(rate), polyphony: 65)
        let solo = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 2)
        func time(_ frame: Double) -> UInt64 {
            AVAudioTime.hostTime(forSeconds: 10 + frame / Double(rate))
        }
        func render(_ count: Int, _ start: Double) -> [Float] {
            var pcm = [Float](repeating: .nan, count: count * 2)
            pcm.withUnsafeMutableBufferPointer { live.render(into: $0, at: time(start)) }
            return pcm
        }

        // Later timestamps arrive first. Both ports use channel 16.
        let next = time(128 - 0.48)
        #expect(live.send(0x9f, 72, 100, port: .b, at: next))
        #expect(live.send(0xbf, 11, 0, port: .a, at: next))
        #expect(live.send(0xbf, 10, 18, port: .b, at: next))
        #expect(live.send(0xbf, 120, 0, port: .a, at: time(128 - 0.52)))
        for i in 0..<64 {
            #expect(live.send(0x9f, UInt8(i + 32), 87, port: .a, at: time(0)))
        }
        #expect(live.send(0x9f, 69, 99, port: .b, at: time(0)))
        solo.send([0x90, 69, 99])
        let before = render(128, 0)
        let alone = solo.render(frames: 128)
        #expect(before.dropLast(2) != alone.dropLast(2))
        #expect(before.suffix(2) == alone.suffix(2))

        solo.send([0x90, 72, 100, 0xb0, 10, 18])
        let after = render(257, 128)
        #expect(after == solo.render(frames: 257))
        #expect(peak(after) > 0)
        #expect(live.overruns == 0)
    }
}
