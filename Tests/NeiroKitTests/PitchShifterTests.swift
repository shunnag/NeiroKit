// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func shifter(_ semitones: Int, mode: Int, feedback: UInt8 = 64) -> [UInt8] {
    let coarse = UInt8(64 + semitones)
    if mode == 7 {
        return shifter(semitones, mode: 6, feedback: feedback)
            + Wire.xg([2, 1, 0x5a, 1]) + Wire.xg([8, 0, 0x11, 0]) + [0xb0, 94, 127]
    }
    if mode == 8 {
        var messages = Wire.gs([0x40, 0x41, 0x22, 1]) + Wire.gs([0x40, 3, 0, 5, 0])
        for (field, value): (UInt8, UInt8) in [(4, 0), (5, 64), (8, 64), (9, 64), (10, coarse),
                                                (13, 127), (18, 0), (21, 0), (0x17, 0)] {
            messages += Wire.gs([0x40, 3, field, value])
        }
        return messages
    }
    if mode == 6 {
        var messages = Wire.xgOn + Wire.xg([2, 1, 0x40, 0x50, 0]) + Wire.xg([2, 1, 0x5b, 0])
        for (field, value): (UInt8, UInt8) in [(0x42, coarse), (0x46, 64), (0x48, 64),
                                                (0x4a, feedback), (0x54, 127)] {
            messages += Wire.xg([2, 1, field, 0, value])
        }
        return messages
    }
    var messages = Wire.gs([0x40, 0x41, 0x22, 1]) + Wire.gs([0x40, 3, 0, 1, 0x61])
    for (field, value): (UInt8, UInt8) in [(3, coarse), (5, feedback), (6, 0), (7, UInt8(mode - 1)),
                                            (0x12, 127), (0x14, 64), (0x17, 0)] {
        messages += Wire.gs([0x40, 3, field, value])
    }
    return messages
}

private let dry: [UInt8] = [0xb0, 91, 0, 93, 0]

@Test func pitchShiftersKeepTheRequestedIntervalAcrossWindowLengths() throws {
    // A4 produces exactly 11 periods per 25 ms. Two heads separated by
    // 5.5 periods would cancel at the midpoint of every GS mode 3 overlap.
    let bank = try Fixture.bank()
    for rate in [44100, 48000, 88200] {
        let s = try Synthesizer(soundFont: bank, sampleRate: rate)
        for mode in 1...8 {
            for shift in [-12, -7, 7, 12] {
                s.reset()
                s.send(shifter(shift, mode: mode) + dry + [0x90, 69, 100])
                let y = s.render(frames: rate / 2)
                let voiced = Array(y.suffix(rate / 2))
                let target = 440 * exp2(Double(shift) / 12)
                let hz = frequency(voiced, rate: rate)
                #expect(abs(hz - target) < 0.2, "Mode \(mode), \(shift) semitones, \(rate) Hz")
            }
        }
    }
}

private func amplitude(_ stereo: [Float], hz: Double, rate: Int) -> Double {
    let count = stereo.count / 2
    var a = 0.0, b = 0.0
    for i in 0..<count {
        let scale = 1 - cos(2 * .pi * Double(i) / Double(count))
        let x = Double(stereo[2 * i]) * scale
        let phase = Double(i) * (2 * .pi * hz / Double(rate))
        a += x * cos(phase)
        b += x * sin(phase)
    }
    return 2 * hypot(a, b) / Double(count)
}

@Test func pitchShiftersPreserveAllThreeNotesOfAMajorChord() throws {
    let rate = 48000
    let s = try Synthesizer(soundFont: Fixture.bank(), sampleRate: rate)
    for mode in [3, 6] {
        var level = 0.0
        for shift in [0, -12, -7, 7, 12] {
            s.reset()
            s.send(shifter(shift, mode: mode) + dry + [0x90, 57, 100, 61, 100, 64, 100])
            _ = s.render(frames: rate / 4)
            let y = s.render(frames: rate / 2)
            if shift == 0 {
                level = amplitude(y, hz: 220, rate: rate)
                #expect(level > 0.001)
            }
            for key in [0, 4, 7] {
                let hz = 220 * exp2(Double(key + shift) / 12)
                let value = amplitude(y, hz: hz, rate: rate)
                #expect(value > 0.25 * level, "Mode \(mode), shift \(shift), expected \(hz) Hz")
            }
        }
    }
}

@Test func pitchShiftersStayInSyncAcrossWrapsAndRenderBlockSizes() throws {
    let rate = 24000
    let font = try Fixture.bank().preparing([.init(bank: 0, program: 0)])
    let frames = rate * 2 + 17
    for mode in [1, 3, 6] {
        let s = try Synthesizer(soundFont: font, sampleRate: rate)
        let live = try LiveInstrument(prepared: font, sampleRate: Double(rate))
        let messages = shifter(7, mode: mode, feedback: 95)
        s.send(messages)
        for packet in messages.split(separator: 0xf7) {
            #expect(live.sendSystemExclusive(Array(packet) + [0xf7]))
        }
        for command: [UInt8] in [[0xb0, 91, 0], [0xb0, 93, 0], [0xb0, 10, 49],
                                  [0x90, 48, 97], [0x90, 55, 106], [0x90, 64, 90]] {
            s.send(command)
            #expect(live.send(command[0], command[1], command[2]))
        }
        let reference = s.render(frames: frames)
        var rendered = Array(repeating: Float.zero, count: frames * 2)
        rendered.withUnsafeMutableBufferPointer { out in
            let sizes = [1, 31, 64, 127, 513]
            var i = 0, block = 0
            while i < frames {
                let end = min(frames, i + sizes[block % sizes.count])
                block += 1
                live.render(into: .init(rebasing: out[2 * i ..< 2 * end]))
                i = end
            }
        }
        let same = rendered.elementsEqual(reference)
        #expect(same, "Mode \(mode)")
        #expect(rendered.allSatisfy { $0.isFinite })
        #expect(peak(Array(rendered.suffix(rate))) > 0.01)
        s.send([0xb0, 120, 0])
        s.reset()
        s.send(messages)
        #expect(s.render(frames: rate).allSatisfy { $0 == 0 })
    }
}

@Test func xgPitchChangeSumsItsInputAndEnsembleDetuneKeepsBothSides() throws {
    let zones = [
        Fixture.Zone(generators: Fixture.base + [(17, -500), (53, 0)]),
        Fixture.Zone(generators: Fixture.base + [(17, 500), (53, 1)]),
    ]
    let bank = try Fixture.bank(Fixture.sf2(opposed: true, zones: zones))
    let s = try Synthesizer(soundFont: bank, sampleRate: 48000)
    s.send(shifter(7, mode: 6) + dry + [0x90, 69, 100])
    #expect(peak(s.render(frames: 24000)) < 1e-6)

    s.send(Wire.xgOn + Wire.xg([2, 1, 0x40, 0x57, 0]) + Wire.xg([2, 1, 0x5b, 0]))
    s.send(Wire.xg([2, 1, 0x42, 0, 64]) + Wire.xg([2, 1, 0x54, 0, 127]))
    s.send(dry + [0x90, 69, 100])
    _ = s.render(frames: 12000)
    let y = s.render(frames: 24000)
    #expect(peak(y) > 0.01)
    #expect(abs(frequency(y, rate: 48000) - 440) < 0.2)
    let residual = stride(from: 0, to: y.count, by: 2).reduce(Float.zero) {
        max($0, abs(y[$1] + y[$1 + 1]))
    }
    #expect(residual < peak(y) * 0.001)
}

@Test func xgPitchChangeReleasesPairedHeadsWhenFinePitchDiverges() throws {
    let s = try Synthesizer(soundFont: Fixture.bank(), sampleRate: 48000)
    s.send(shifter(7, mode: 6) + dry + [0x90, 69, 100])
    _ = s.render(frames: 12000)
    let y = s.render(frames: 24000)
    #expect(peak(y) > 0.01)
    #expect(abs(frequency(y, rate: 48000) - 659.255) < 0.2)
    #expect(abs(frequency(Array(y.dropFirst()), rate: 48000) - 659.255) < 0.2)
    // Move just the right fine pitch by 50 cents during a sustained note.
    s.send(Wire.xg([2, 1, 0x48, 0, 114]))
    _ = s.render(frames: 12000)
    let z = s.render(frames: 24000)
    #expect(abs(frequency(z, rate: 48000) - 659.255) < 0.2)
    #expect(abs(frequency(Array(z.dropFirst()), rate: 48000) - 678.572) < 0.2)
}

@Test func pitchShiftersKeepNewAttacksOnTimeDuringHeldChords() throws {
    let bank = try Fixture.bank()
    let s = try Synthesizer(soundFont: bank, sampleRate: 48000)
    for mode in [1, 3, 5, 6, 7, 8] {
        for shift in [-12, -7, 7, 12] {
            let patch = shifter(shift, mode: mode) + dry
            for start in [17416, 20582, 27232] {
                func play(_ chord: Bool, _ extra: Bool) -> [Float] {
                    s.reset()
                    s.send(patch)
                    if chord { s.send([0x90, 48, 100, 55, 100]) }
                    _ = s.render(frames: start)
                    if extra { s.send([0x90, 72, 100]) }
                    return s.render(frames: 4800)
                }
                let held = play(true, false)
                let both = play(true, true)
                let solo = play(false, true)
                let isolated = try #require(solo.firstIndex { abs($0) > 1e-5 })
                let added = try #require(both.indices.first { abs(both[$0] - held[$0]) > 1e-5 })
                #expect(abs(added / 2 - isolated / 2) <= 1, "Mode \(mode), shift \(shift) at \(start)")
            }
        }
    }
}
