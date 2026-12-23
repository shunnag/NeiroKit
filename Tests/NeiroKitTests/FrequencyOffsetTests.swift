// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

// A fraction of a hertz matters here. Interpolate the positive crossings
// of the fixture sine instead of rounding them to integer sample positions.
private func partFrequency(_ synth: Synthesizer, rate: Int = 44_000) -> Double {
    _ = synth.render(frames: 2048)
    let pcm = synth.render(frames: rate / 4)
    var first = -1.0, last = 0.0, count = 0
    for i in stride(from: 2, to: pcm.count, by: 2) where pcm[i - 2] <= 0 && pcm[i] > 0 {
        let a = Double(pcm[i - 2]), b = Double(pcm[i])
        last = Double(i / 2 - 1) - a / (b - a)
        if count == 0 { first = last }
        count += 1
    }
    return count > 1 ? Double(rate * (count - 1)) / (last - first) : 0
}

private enum OffsetMode: CaseIterable {
    case gs, xg

    var reset: [UInt8] { self == .gs ? Wire.gsReset : Wire.xgOn }

    func offset(_ steps: Int) -> [UInt8] {
        let data = [UInt8((128 + steps) >> 4), UInt8((128 + steps) & 15)]
        return self == .gs ? Wire.gs([0x40, 0x11, 0x17] + data) : Wire.xg([8, 0, 9] + data)
    }

    func shift(_ semitones: Int) -> [UInt8] {
        let d = UInt8(64 + semitones)
        return self == .gs ? Wire.gs([0x40, 0x11, 0x16, d]) : Wire.xg([8, 0, 8, d])
    }

    func transpose(_ semitones: Int) -> [UInt8] {
        let d = UInt8(64 + semitones)
        return self == .gs ? Wire.gs([0x40, 0, 5, d]) : Wire.xg([0, 0, 6, d])
    }
}

private let dryPiano: [UInt8] = [0xb0, 91, 0, 93, 0]

@Test func detuneStaysInHertzAfterPartAndMasterTransposition() throws {
    let bank = try Fixture.bank()
    let prepared = try bank.preparing([SoundFontAddress(bank: 0, program: 0)])
    for mode in OffsetMode.allCases {
        for (sound, rate) in [(bank, 44_100), (prepared, 96_000)] {
            let s = try Synthesizer(soundFont: sound, sampleRate: rate)
            s.send(mode.reset + dryPiano + mode.shift(12) + mode.offset(10))
            s.send([0x90, 69, 120])
            #expect(abs(partFrequency(s, rate: rate) - 881) < 0.002)
            s.send(mode.offset(-10))
            #expect(abs(partFrequency(s, rate: rate) - 879) < 0.002)
            s.send(mode.shift(0) + mode.transpose(-12))
            #expect(abs(partFrequency(s, rate: rate) - 219) < 0.002)
            s.send(mode.offset(0))
            #expect(abs(partFrequency(s, rate: rate) - 220) < 0.002)
        }
    }
}

@Test func detuneUsesThePartPitchAfterRegisteredTuningAndRestore() throws {
    for mode in OffsetMode.allCases {
        let s = try Fixture.synth()
        // RPN 2 for +12 semitones, RPN 1 for +50 cents.
        let rpn: [UInt8] = [0xb0, 101, 0, 100, 2, 6, 76, 100, 1, 6, 96, 38, 0]
        s.send(mode.reset + dryPiano + rpn + mode.offset(120))
        let saved = try s.snapshot()
        let hz = 880 * exp2(0.5 / 12.0)
        for restore in [false, true] {
            if restore {
                s.reset()
                try s.restore(saved)
            }
            s.send([0x90, 69, 110])
            #expect(abs(partFrequency(s) - (hz + 12)) < 0.002)
            s.send(mode.offset(0))
            #expect(abs(partFrequency(s) - hz) < 0.002)
        }
    }
}

@Test func xgDetuneFollowsThePartWhenItsReceiveChannelChanges() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + Wire.xg([8, 4, 4, 127]) + Wire.xg([8, 2, 4, 4]))
    s.send(Wire.xg([8, 2, 9, 8, 10]))
    s.send([0x92, 69, 120])
    #expect(partFrequency(s) == 0)
    s.send([0x82, 69, 0, 0xb4, 91, 0, 93, 0, 0x94, 57, 120])
    #expect(abs(partFrequency(s) - 221) < 0.002)
    // Another part, truncated data and invalid nibbles must leave the pitch alone.
    s.send(Wire.xg([8, 4, 9, 7, 6]) + Wire.xg([8, 2, 9, 7]) + Wire.xg([8, 2, 9, 8, 16]))
    #expect(abs(partFrequency(s) - 221) < 0.002)
    s.send(Wire.xg([8, 2, 9, 7, 6]))
    #expect(abs(partFrequency(s) - 219) < 0.002)
}

@Test func heldDetuneFollowsMasterAndScaleTuning() throws {
    for mode in OffsetMode.allCases {
        let s = try Fixture.synth()
        s.send(mode.reset + dryPiano + mode.shift(12) + mode.offset(-120))
        s.send([0x90, 69, 100])
        #expect(abs(partFrequency(s) - 868) < 0.002)
        // Master tuning +25 cents (0x400 + 250), then A only -12 cents.
        let master: [UInt8] = [0, 4, 15, 10]
        if mode == .gs {
            s.send(Wire.gs([0x40, 0, 0] + master))
            var scale = [UInt8](repeating: 64, count: 12)
            scale[9] = 52
            s.send(Wire.gs([0x40, 0x11, 0x40] + scale))
        } else {
            s.send(Wire.xg([0, 0, 0] + master))
            s.send(Wire.xg([8, 0, 0x4a, 52]))
        }
        let tuned = 880 * exp2(13.0 / 1200)
        #expect(abs(partFrequency(s) - (tuned - 12)) < 0.002)
        s.send(mode.offset(0))
        #expect(abs(partFrequency(s) - tuned) < 0.002)
    }
}

@Test func transposedUnisonStillBeatsOncePerSecond() throws {
    // A 1 Hz difference cancels the two identical sine layers after half
    // a second. A scaled 2 Hz difference would reinforce them instead.
    let rate = 44_000
    for mode in OffsetMode.allCases {
        let s = try Fixture.synth()
        s.send(mode.reset + mode.transpose(12) + mode.offset(10))
        s.send(dryPiano + [0xb1, 91, 0, 93, 0])
        s.send([0x90, 69, 100, 0x91, 69, 100])
        let pcm = s.render(frames: rate + 512)
        func energy(around center: Int) -> Float {
            var power: Float = 0
            for i in (center - 512)..<(center + 512) {
                power += pcm[2 * i] * pcm[2 * i]
            }
            return power
        }
        let peak = energy(around: rate)
        #expect(peak > 0)
        #expect(energy(around: rate / 2) < peak * 0.01)
    }
}
