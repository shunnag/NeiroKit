// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func patch(_ type: Int, edits: [(UInt8, UInt8)] = []) -> [UInt8] {
    var s = Wire.gs([0x40, 0x41, 0x22, 1])
    s += Wire.gs([0x40, 3, 0, UInt8(type >> 8), UInt8(type & 127)])
    s += set(0x17, 0)
    for (address, value) in edits { s += set(address, value) }
    return s
}

private func set(_ address: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.gs([0x40, 3, address, value])
}

private let note: [UInt8] = [0xb0, 91, 0, 93, 0, 0x90, 69, 121]
private let flat: [(UInt8, UInt8)] = [(4,64), (6,64), (9,64), (12,64)]

private func instrument(_ rate: Int = 44000, _ cycles: Int = 1) throws -> Synthesizer {
    let bank = try Fixture.bank(Fixture.sf2(cycles: cycles))
    return try Synthesizer(soundFont: bank, sampleRate: rate, configuration: .init(profile: .sc88Pro))
}

private func play(_ s: Synthesizer, _ data: [UInt8], _ frames: Int = 4400) -> [Float] {
    s.reset()
    s.send(data + note)
    return s.render(frames: frames)
}

@Test func gsInsertStereoEQPreservesLeftAndRightAndSelectsFourBands() throws {
    let s = try instrument()
    let eq = patch(0x100, edits: flat)
    let dry = play(s, [])
    #expect(dry == play(s, eq))
    let left = play(s, eq + [0xb0, 10, 0])
    #expect(peak(left) > 0 && peak(left, channel: 1) < 0.00001)
    for address: UInt8 in [4, 6, 9, 12] {
        let edit = set(7, 24) + set(10, 24) + set(address, 76)
        #expect(play(s, eq + edit) != dry)
    }
    let cut = play(s, eq + set(7, 24) + set(9, 52))
    let boost = play(s, eq + set(7, 24) + set(9, 76))
    #expect(peak(cut) < 0.7 * peak(dry))
    #expect(peak(boost) > 2.5 * peak(dry))
}

@Test func gsInsertMonoProgramsIgnorePartAndMasterPanButKeepTheirOwn() throws {
    let s = try instrument()
    let pan = Wire.gs([0x40, 0, 6, 127]) + [0xb0, 10, 0]
    for type in [0x101, 0x103, 0x110, 0x111] {
        let s1 = patch(type)
        let centered = play(s, s1)
        #expect(peak(centered) > 0)
        #expect(play(s, s1 + pan) == centered)
        let left = play(s, s1 + pan + set(0x15, 1))
        #expect(peak(left) > 0 && peak(left, channel: 1) == 0)
        let right = play(s, s1 + pan + set(0x15, 127))
        #expect(peak(right) == 0 && peak(right, channel: 1) > 0)
        let boost = Wire.gs([0x40, 2, 1, 76])
        let wet = play(s, s1 + pan + boost)
        #expect(wet != centered)
        #expect(play(s, s1 + pan + boost + set(0x1f,0)) == centered)
    }
}

@Test func gsInsertControlSourcesAreRelativeAndOnlyAssignedPartsCanMoveThem() throws {
    let s = try instrument()
    let eq = patch(0x100, edits: flat + [(0x16, 0), (0x1b, 16), (0x1c, 127)])
    let dry = play(s, [])
    #expect(peak(play(s, eq + [0xb1, 16, 127])) == 0)
    #expect(play(s, eq + [0xb0, 16, 127]) == dry)
    let expected = play(s, eq + set(0x16,64))
    #expect(play(s, eq + [0xb0,16,127,16,64]) == expected)
    // Channel pressure can also modulate the SF2 voice. Use the same
    // pressure in the fixed-level comparison and isolate the EFX route.
    let pressure = play(s, eq + set(0x16,64) + [0xd0,64])
    #expect(play(s, eq + set(0x1b,0x60) + [0xd0,64]).elementsEqual(pressure))
    #expect(peak(play(s, eq + set(0x1b,0x61) + [0xe0,0,64])) == 0)
    let inverted = set(0x16,127) + set(0x1c,0)
    #expect(peak(play(s, eq + inverted + [0xb0,16,127])) == 0)
    let gate = patch(0x156, edits: [(0x1d, 17), (0x1e, 0), (0x16,127)])
    #expect(peak(play(s, gate + [0xb0,17,127])) == 0)
    #expect(peak(play(s, gate + [0xb0,17,127,121,0])) > 0)
}

@Test func gsInsertToneProgramsRecallControllersAndRejectInvalidAddresses() throws {
    let s = try instrument()
    let restore = try instrument()
    for type in [0x100,0x101,0x102,0x103,0x110,0x111,0x156] {
        let setup = patch(type, edits: [(0x1b,16), (0x1c,35), (0x1d,17), (0x1e,104)])
        s.reset()
        // End running status before comparing with another complete SysEx.
        s.send(setup + [0xb0,16,80,17,96] + set(0x17,0))
        let state = try s.snapshot()
        s.send(set(2,1) + set(0x1b,98) + set(0x1f,2))
        #expect(try s.snapshot() == state)
        s.send(note)
        let whole = s.render(frames: 4200)
        #expect(whole.allSatisfy { $0.isFinite })
        #expect(peak(whole) + peak(whole, channel: 1) > 0)
        _ = restore.render(frames: 843)
        try restore.restore(state)
        #expect(try restore.snapshot() == state)
        restore.send(note)
        var split: [Float] = []
        for size in [1,63,500,37,3599] { split += restore.render(frames: size) }
        #expect(split.elementsEqual(whole), "GS type \(type)")
    }
}

@Test func gsInsertDriveAndEnhancerListenToTheirIndividualFields() throws {
    let s = try instrument(48000, 5)
    let enhancer = patch(0x102, edits: [(0x13,64), (4,0)])
    #expect(play(s, enhancer).elementsEqual(play(s, [])))
    #expect(!play(s, enhancer + set(4,127)).elementsEqual(play(s, [])))
    for type in [0x110,0x111] {
        let amp = patch(type)
        let direct = play(s, amp + set(5,0))
        let quieter = play(s, amp + set(5,0) + set(3,1))
        #expect(!quieter.elementsEqual(direct))
        var previous = direct
        for cabinet: UInt8 in 0...3 {
            let wet = play(s, amp + set(4,cabinet))
            #expect(!wet.elementsEqual(previous))
            previous = wet
        }
    }
}

@Test func gsInsertMovingEffectsKeepTimeThroughSilenceAndSplitRendering() throws {
    let x = try instrument()
    let y = try instrument()
    let types = [0x120,0x121,0x122,0x123,0x124,0x125,0x126,0x140,0x141,0x142,0x143,0x144,
                 0x151,0x160,0x161,0x170,0x171,0x172,0x173,0x300,0x500]
                + Array(0x200...0x20b) + Array(0x400...0x406) + Array(0x1100...0x1108)
    for type in types {
        x.reset()
        y.reset()
        let setup = patch(type)
        x.send(setup)
        y.send(setup)
        x.advance(frames: 521)
        _ = y.render(frames: 521)
        if type == 0x122 {
            x.send(set(13,127))
            y.send(set(13,127))
        }
        x.advance(frames: 39317)
        for frames in [13,66,5407,79,33752] { _ = y.render(frames: frames) }
        x.send(note)
        y.send(note)
        let whole = x.render(frames: 19072)
        var chunks: [Float] = []
        for frames in [1,7,33,4000,86,651,1837,12457] { chunks += y.render(frames: frames) }
        #expect(whole.allSatisfy { $0.isFinite })
        #expect(peak(whole) + peak(whole,channel: 1) > 0)
        #expect(whole.elementsEqual(chunks), "GS type \(type)")
    }
}

@Test func gsInsertTremoloAndPanRespectWaveformDepthAndClock() throws {
    let s = try instrument()
    // 0x63 is 5 Hz, or 4,400 frames per half period at 44 kHz.
    let depth: [(UInt8, UInt8)] = [(3,1), (4,99), (5,127)]
    let trem = play(s, patch(0x125, edits: depth), 9400)
    let pan = play(s, patch(0x126, edits: depth), 9400)
    func audible(_ audio: [Float], _ start: Int, _ channel: Int) -> Bool {
        peak(Array(audio[(start*2)..<(start*2+600)]), channel: channel) > 0.001
    }
    for offset in [500,5000,9000] {
        let first = offset != 5000
        #expect(audible(trem, offset, 0) == first)
        #expect(audible(trem, offset, 1) == first)
        #expect(audible(pan, offset, 0) == !first)
        #expect(audible(pan, offset, 1) == first)
    }
    let dry = play(s, [])
    #expect(play(s, patch(0x125, edits: [(5,0)])).elementsEqual(dry))
    let slow = play(s, patch(0x125, edits: [(4,0), (5,127)]))
    let fast = play(s, patch(0x125, edits: [(4,127), (5,127)]))
    #expect(peak(fast) > 5 * peak(slow))
    for shape: UInt8 in 1...4 {
        let settings = patch(0x126)
        let a = play(s, settings + set(3,shape-1))
        let b = play(s, settings + set(3,shape))
        #expect(!a.elementsEqual(b))
    }
}

@Test func gsInsertModulatedDelayChecksPreDelayWetDryAndStereoWidth() throws {
    let s = try instrument()
    let tests: [(Int, UInt8, UInt8)] = [(0x123,5,7), (0x124,3,5), (0x140,3,5), (0x141,3,5),
                                        (0x142,5,7), (0x143,3,5), (0x144,3,5)]
    for (type, time, depth) in tests {
        var edits: [(UInt8,UInt8)] = [(time,60), (depth,0), (0x12,127), (0x16,127)]
        if type == 0x140 { edits += [(6,0),(7,64)] }
        let setup = patch(type, edits: edits)
        let wet = play(s, setup)
        // No modulation, no signal before the 10 ms tap.
        #expect(wet.prefix(880).allSatisfy { $0 == 0 })
        #expect(peak(wet) > 0)
        let dry = play(s, [])
        #expect(play(s, setup + set(0x12,0)).elementsEqual(dry))
    }
    let stereo = patch(0x142, edits: [(9,0), (0x12,127)])
    let mono = play(s, stereo)
    #expect(stride(from: 2, to: mono.count, by: 2).allSatisfy { mono[$0] == mono[$0+1] })
    let wide = play(s, stereo + set(9,90))
    #expect(stride(from: 2, to: wide.count, by: 2).contains { abs(wide[$0] - wide[$0+1]) > 0.01 })
}

@Test func gsInsertLimiterAndCompressorUseEnvelopeAndPostGain() throws {
    let s = try instrument()
    let limited = patch(0x131, edits: [(3,0), (4,3), (5,127)])
    let unity = patch(0x131, edits: [(3,127), (4,3), (5,127)])
    let dry = play(s, unity)
    let wet = play(s, limited)
    #expect(peak(wet) < 0.5 * peak(dry))
    let ratio = peak(play(s, limited + set(6,1))) / peak(wet)
    #expect(abs(ratio - 1.9953) < 0.001)
    let soft = play(s, limited + set(4,0))
    #expect(peak(soft) > peak(wet))
    let low = play(s, patch(0x130, edits: [(4,0)]))
    let high = play(s, patch(0x130, edits: [(4,127)]))
    #expect(!low.elementsEqual(high))
}

@Test func gsInsertFeedbackMatchesRolandsPositiveAndInvertedCC17Examples() throws {
    let s = try instrument()
    let flange = patch(0x123)
    let positive = flange + set(8,0) + set(0x1d,17) + set(0x1e,127)
    let negative = flange + set(8,127) + set(0x1d,17) + set(0x1e,0)
    for cc: UInt8 in [0,15,16,62,63,64,65,66,112,113,127] {
        let value = min(113, max(cc,15))
        let up = play(s, flange + set(8,value))
        let down = play(s, flange + set(8,128-value))
        #expect(play(s, positive + [0xb0,17,cc]).elementsEqual(up))
        #expect(play(s, negative + [0xb0,17,cc]).elementsEqual(down))
    }
}

private func burst() throws -> Synthesizer {
    let zone = Fixture.Zone(generators: [(33, -32768), (34, -32768), (53, 0)])
    return try Synthesizer(soundFont: Fixture.bank(Fixture.sf2(zones: [zone])), sampleRate: 44000,
                           configuration: .init(profile: .sc88Pro))
}

private func tapPeak(_ x: [Float], _ start: Int, _ side: Int = 0) -> Float {
    peak(Array(x[(start*2)..<((start+120)*2)]), channel: side)
}

@Test func gsInsertDelayUsesExactStereoTimesWithCrossFeedbackAndPhase() throws {
    let s = try burst()
    // 10 ms and 20 ms, wet only, no feedback or damping.
    let fx = patch(0x150, edits: [(3,60), (4,70), (5,64), (10,127), (0x12,127)])
    let x = play(s, fx)
    let dry = play(s, [])
    let maxLeft = peak(dry)
    #expect(x.prefix(880).allSatisfy { $0 == 0 })
    #expect(tapPeak(x, 440) == maxLeft)
    #expect(tapPeak(x, 440, 1) == 0)
    #expect(tapPeak(x, 880, 1) == peak(dry,channel: 1))
    #expect(tapPeak(x, 880) == 0)
    let inverted = play(s, fx + set(7,1))
    #expect(stride(from: 0, to: x.count, by: 2).allSatisfy { x[$0] == -inverted[$0] })
    let source = fx + set(5,89) + [0xb0,10,0]
    let normal = play(s, source)
    let cross = play(s, source + set(6,1))
    #expect(abs(tapPeak(normal,880) / tapPeak(normal,440) - 0.5) < 1e-5)
    #expect(tapPeak(cross,880) < 1e-6)
    #expect(abs(tapPeak(cross,1320,1) / tapPeak(cross,440) - 0.5) < 1e-5)
}

@Test func gsInsertMultiTapReturnsStaySilentUntilTheirOwnDelay() throws {
    let s = try burst()
    let fx = set(0x12,127)
    let triple = play(s, patch(0x152) + fx + set(6,64), 16000)
    #expect(triple.prefix(2*8800).allSatisfy { $0 == 0 })
    #expect(tapPeak(triple,8800) > 0.01 && tapPeak(triple,8800,1) == 0)
    #expect(tapPeak(triple,10340) == 0 && tapPeak(triple,10340,1) > 0.01)
    #expect(tapPeak(triple,13200) == tapPeak(triple,13200,1))
    let quad = play(s, patch(0x153) + fx + set(11,64), 44000)
    for t in [8800,13200,17600,22000] {
        #expect(tapPeak(quad,t) + tapPeak(quad,t,1) > 0.01)
    }
    let single = patch(0x154, edits: [(3,120),(5,64),(0x12,127)])
    let long = play(s, single, 44500)
    #expect(long.prefix(88000).allSatisfy { $0 == 0 })
    #expect(tapPeak(long,44000) > 0.01)
}

@Test func gsInsertRoomsApplyPreDelayAndNeverReadThePreviousProgram() throws {
    let s = try burst()
    var last: [Float] = []
    for kind: UInt8 in 0...5 {
        let fx = patch(0x155, edits: [(3,kind),(4,60),(0x12,127)])
        let x = play(s, fx, 12000)
        #expect(x.prefix(880).allSatisfy { $0 == 0 })
        #expect(tapPeak(x,440) > 0)
        #expect(x.suffix(14000).contains { abs($0) > 1e-7 })
        #expect(!x.elementsEqual(last))
        last = x
        s.send(patch(0x154))
        #expect(s.render(frames: 60000).allSatisfy { $0 == 0 })
    }
}

private func upwardCrossings(_ x: [Float], _ side: Int, from frame: Int = 0) -> Int {
    var count = 0
    for i in stride(from: 2 * frame + side + 2, to: x.count, by: 2) {
        if x[i] >= 0 && x[i-2] < 0 { count += 1 }
    }
    return count
}

@Test func gsInsertShiftsTwoIntervalsAndReturnsFeedbackThroughPreDelay() throws {
    let s = try instrument(44000, 2)
    let dual = patch(0x160, edits: [(3,76),(4,64),(6,1),(7,52),(8,64),(10,127),(0x12,127)])
    let x = play(s, dual, 13200)
    // Input at 880 Hz, count 250 ms after the first grain.
    #expect(abs(upwardCrossings(x,0,from:2200) - 440) <= 1)
    #expect(abs(upwardCrossings(x,1,from:2200) - 110) <= 1)
    let pulse = try burst()
    let repeatFX = patch(0x161, edits: [(3,64),(5,89),(6,60),(0x12,127),(0x14,64)])
    let y = play(pulse, repeatFX)
    #expect(y.prefix(880).allSatisfy { $0 == 0 })
    #expect(tapPeak(y,440) > 0)
    #expect(abs(tapPeak(y,881) / tapPeak(y,440) - 0.5) < 1e-5)
    #expect(abs(tapPeak(y,1322) / tapPeak(y,440) - 0.25) < 1e-5)
}

@Test func gsInsertSpatialPositionFollowsAzimuthDirectionAndOutputMode() throws {
    let s = try instrument()
    let left = patch(0x171, edits: [(3,32)])
    let right = patch(0x171, edits: [(3,96)])
    let a = play(s, left)
    let b = play(s, right)
    #expect(peak(a) > 3 * peak(a,channel:1))
    #expect(peak(b,channel:1) > 3 * peak(b))
    #expect(a.elementsEqual(play(s, left + [0xb0,10,127])))
    #expect(!a.elementsEqual(play(s, left + set(0x11,1))))
    let stopped = patch(0x170, edits: [(3,32),(6,0)])
    #expect(a.elementsEqual(play(s, stopped)))
    let cw = patch(0x170, edits: [(4,99)])
    let ccw = cw + set(5,0)
    let x = play(s, cw)
    let y = play(s, ccw)
    #expect(tapPeak(x,2200,1) > 3 * tapPeak(x,2200))
    #expect(tapPeak(y,2200) > 3 * tapPeak(y,2200,1))
}

@Test func gsInsertLoFiChoosesMonoAndStereoAndFiltersHeldSamples() throws {
    let s = try instrument()
    let dry = play(s, [])
    let fx = patch(0x172)
    let mono = play(s, fx)
    #expect(!mono.elementsEqual(dry))
    #expect(mono.elementsEqual(play(s, fx + [0xb0,10,0])))
    #expect(!mono.elementsEqual(play(s, fx + set(4,8))))
    let stereo = patch(0x173) + [0xb0,10,0]
    let left = play(s, stereo)
    #expect(peak(left) > 0 && peak(left,channel:1) == 0)
    #expect(peak(play(s, stereo + set(0x11,0)),channel:1) > 0)
    #expect(!left.elementsEqual(play(s, stereo + set(4,2))))
}

@Test func gsInsertLoFiNoiseRunsOnlyWhileRoutedAndReplaysDeterministically() throws {
    let s = try instrument()
    func render(_ setup: [UInt8]) -> [Float] {
        s.reset()
        s.send(setup)
        return s.render(frames: 44000)
    }
    let setup = patch(0x173)
    #expect(peak(render(setup)) == 0)
    let hum = setup + set(16,127)
    let fifty = render(hum)
    #expect(abs(upwardCrossings(fifty,0) - 50) <= 1)
    #expect(abs(upwardCrossings(render(hum + set(14,1)),0) - 60) <= 1)
    #expect(peak(render(hum + set(0x12,0))) == 0)
    for address: UInt8 in [6,10,13,16] {
        let program = setup + set(address,99)
        let x = render(program)
        #expect(peak(x) > 0)
        #expect(x.elementsEqual(render(program)))
        s.send(Wire.gs([0x40,0x41,0x22,0]))
        #expect(peak(s.render(frames: 4096)) == 0)
    }
    let white = setup + set(10,127)
    #expect(!render(white).elementsEqual(render(white + set(8,1))))
}

@Test func gsInsertSeriesRetainBothHistoryWindowsAndRespectStageBalances() throws {
    let pulse = try burst()
    for type in [0x209,0x20a,0x20b] {
        // LFO depths zero, feedback zero. A 10 ms tap feeds a 20 ms
        // tap. The two delayed impulses must not share write heads.
        let first: [(UInt8,UInt8)] = [(3,60),(5,0),(6,64),(7,127)]
        let last: [(UInt8,UInt8)] = [(8,70),(9,64),(10,type == 0x20b ? 0 : 127),(11,64),(12,127)]
        let fx = patch(type, edits: first + last)
        for a: UInt8 in [0,127] {
            for b: UInt8 in [0,127] {
                let delayed = play(pulse, fx + set(7,a) + set(12,b))
                let index = (a == 0 ? 0 : 440) + (b == 0 ? 0 : 880)
                #expect(delayed.prefix(2 * index).allSatisfy { $0 == 0 })
                #expect(tapPeak(delayed,index) > 0)
                #expect(delayed.suffix(from: 2 * (index + 120)).allSatisfy { $0 == 0 })
            }
        }
    }
}

@Test func gsInsertSeriesSelectTheDryChannelAndOnlyFilterFeedback() throws {
    let s = try instrument()
    let pan = Wire.gs([0x40,0,6,127]) + [0xb0,10,0]
    for type in 0x200...0x208 {
        let dry = patch(type) + set(12,0)
        if type < 0x206 {
            #expect(play(s, dry).elementsEqual(play(s, dry + pan)))
            let left = play(s, dry + pan + set(4,1))
            #expect(peak(left) > 0 && peak(left,channel:1) == 0)
            #expect(!play(s, dry + set(6,0)).elementsEqual(play(s, dry + set(6,1))))
        } else {
            #expect(peak(play(s, dry + pan)) < 1e-5)
        }
        #expect(!play(s, dry).elementsEqual(play(s, dry + set(12,127))))
    }
    let pulse = try burst()
    let fx = patch(0x208, edits: [(8,60),(9,90),(12,127)])
    let full = play(pulse, fx + set(10,127))
    let low = play(pulse, fx + set(10,0))
    #expect(full.prefix(2*880).elementsEqual(low.prefix(2*880)))
    #expect(tapPeak(low,880) < tapPeak(full,880))
}

@Test func gsInsertRotaryMultiAcceptsBothDocumentedIDsAndCorrectsBeforeRotating() throws {
    let s = try instrument()
    let data = patch(0x300)
    let normal = play(s, data)
    #expect(normal.elementsEqual(play(s, patch(0x20c))))
    #expect(normal.elementsEqual(play(s, data + [0xb0,10,0])))
    #expect(!normal.elementsEqual(play(s, data + set(4,0))))
    #expect(!normal.elementsEqual(play(s, data + set(8,52))))
    #expect(!normal.elementsEqual(play(s, data + set(19,127))))
    let c = data + set(0x1d,17) + set(0x1e,127)
    #expect(play(s,c + [0xb0,17,127]).elementsEqual(play(s, data + set(19,127))))
}

@Test func gsInsertParallelProgramsKeepInputAndOutputPansIndependent() throws {
    let s = try instrument()
    let left: [UInt8] = [0xb0,10,0], right: [UInt8] = [0xb0,10,127]
    for type in 0x1100...0x1108 {
        // Deliberately exchange returns. Moving Pan on a return must
        // never feed the other processor.
        let data = patch(type, edits: [(0x12,127),(0x14,1)])
        let a = play(s, data + left)
        let b = play(s, data + right)
        #expect(peak(a,channel:1) > 0.0001 && peak(a) < 1e-6)
        #expect(peak(b) > 0.0001 && peak(b,channel:1) < 1e-6)
        let muteLeft = data + set(0x13,0), muteRight = data + set(0x15,0)
        #expect(peak(play(s, muteLeft + left),channel:1) == 0)
        #expect(peak(play(s, muteRight + right)) == 0)
        #expect(peak(play(s, muteLeft + right)) == peak(b))
        #expect(peak(play(s, muteRight + left),channel:1) == peak(a,channel:1))
    }
}

@Test func gsInsertParallelTimingAndControllerRoutesStaySeparate() throws {
    let s = try burst()
    let setup = patch(0x1100, edits: [(3,60),(5,0),(7,127),(8,70),(9,64),(12,127),
                                      (0x12,1),(0x14,127),(0x16,127)])
    let x = play(s, setup)
    #expect(tapPeak(x,440) > 0 && tapPeak(x,440,1) == 0)
    #expect(tapPeak(x,880) == 0 && tapPeak(x,880,1) > 0)
    let control = setup + set(0x1d,17) + set(0x1e,0)
    let y = play(s, control + [0xb0,17,127])
    #expect(tapPeak(y,440) == tapPeak(x,440))
    #expect(tapPeak(y,880,1) == 0 && tapPeak(y,0,1) > 0)
}

@Test func gsInsertGuitarStagesRespectSwitchesAndFlangerOnlyFeedback() throws {
    let s = try instrument()
    for type in 0x400...0x405 {
        let setup = patch(type)
        let active = play(s, setup)
        let toggle: UInt8 = type == 0x404 ? 8 : 6
        let cf: UInt8 = type == 0x401 || type == 0x405 ? 17 : type == 0x403 ? 12 : 14
        #expect(!active.elementsEqual(play(s, setup + set(toggle,0))))
        #expect(active.elementsEqual(play(s, setup + [0xb0,10,0])))
        let feedback = set(cf+3,64)
        #expect(active.elementsEqual(play(s, setup + feedback)))
        let flange = setup + set(cf,1)
        #expect(!play(s, flange).elementsEqual(play(s, flange + feedback)))
        #expect(play(s, flange + set(cf+4,0)).elementsEqual(play(s, setup + set(cf+4,0))))
    }
    let bypass = patch(0x400, edits: [(6,0),(13,0),(18,0),(21,0),(22,127)])
    let dry = play(s, bypass)
    #expect(dry.elementsEqual(play(s, bypass + set(8,0) + set(11,52) + set(12,76))))
    let pulse = try burst()
    let echo = bypass + set(19,127) + set(20,0) + set(21,127)
    let result = play(pulse, echo, 28400)
    #expect(tapPeak(result,0) == tapPeak(result,27940))
    #expect(result[(120*2)..<(27940*2)].allSatisfy { $0 == 0 })
}

@Test func gsInsertRhodesAndKeyboardRetainTheirStereoDirectPaths() throws {
    let s = try instrument()
    let piano = patch(0x406, edits: [(4,0),(9,0),(16,0),(21,0)])
    let key = patch(0x500, edits: [(4,0),(5,64),(8,64),(9,64),(13,0),(18,0),(21,0),(22,127)])
    let left: [UInt8] = [0xb0,10,0]
    let dry = play(s, left)
    for fx in [piano,key] { #expect(dry.elementsEqual(play(s, fx + left))) }
    for address: UInt8 in [4,9,16] {
        #expect(!dry.elementsEqual(play(s, piano + set(address,127) + left)))
    }
    let trem = piano + set(21,1) + set(20,127)
    #expect(!play(s, trem).elementsEqual(play(s, trem + set(17,1))))
    for address: UInt8 in [4,8,13,18,21] {
        #expect(!dry.elementsEqual(play(s, key + set(address, address == 8 ? 72 : 127) + set(19,4) + left)))
    }
    let ring = key + set(4,127)
    #expect(!play(s, ring + set(3,1)).elementsEqual(play(s, ring + set(3,90))))
    let shift = key + set(13,127)
    #expect(!play(s, shift).elementsEqual(play(s, shift + set(10,52))))
}

private let gsTypes: [Int] = {
    let groups = [0x100...0x103,0x110...0x111,0x120...0x126,0x130...0x131,
                  0x140...0x144,0x150...0x157,0x160...0x161,0x170...0x173,
                  0x200...0x20b,0x300...0x300,0x400...0x406,0x500...0x500,0x1100...0x1108]
    return groups.flatMap { Array($0) }
}()

@Test func gsInsertAllProgramsRecallStateAndHonorGlobalLevel() throws {
    #expect(Set(gsTypes).count == 64)
    let s = try instrument(48000)
    let restored = try instrument(48000)
    for type in gsTypes {
        let fx = patch(type)
        s.reset()
        s.send(fx)
        let state = try s.snapshot()
        s.send(note)
        let x = s.render(frames: 20011)
        #expect(x.allSatisfy { $0.isFinite })
        #expect(peak(x) + peak(x,channel:1) > 0.00001, "type \(type)")
        try restored.restore(state)
        #expect(try restored.snapshot() == state)
        restored.send(note)
        var y: [Float] = []
        for n in [1,64,191,4096,15659] { y += restored.render(frames: n) }
        #expect(x.elementsEqual(y), "restored type \(type)")
        let muted = play(s, fx + set(0x16,0), 16000)
        #expect(muted.allSatisfy { $0 == 0 }, "muted type \(type)")
    }
}

@Test func gsInsertIntegerMixerAdvancesModulationDuringSilence() throws {
    let s = try instrument()
    let fx = patch(0x125, edits: [(3,1),(4,99),(5,127)])
    s.send(fx)
    var others = [Int32](repeating: 0x12345678, count: 10000)
    others.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    #expect(others.allSatisfy { $0 == 0x12345678 })
    s.send(note)
    var pcm = [Int32](repeating: 0, count: 12000)
    pcm.withUnsafeMutableBufferPointer { s.mix(into: $0) }
    s.reset()
    s.send(fx)
    _ = s.render(frames: 5000)
    s.send(note)
    let expected = s.render(frames: 6000)
    #expect(peak(expected) > 0)
    #expect(pcm.elementsEqual(expected.map { Int32(($0 * 32768).rounded()) }))
}

@Test func gsInsertBoundsAndLiveChangesAtExtremeRates() throws {
    for rate in [8000, 44100, 384000] {
        let s = try instrument(rate)
        for type in gsTypes {
            s.reset()
            s.send(patch(type, edits: [(0x1b,16),(0x1c,127),(0x1d,17),(0x1e,0)]) + note)
            for value: UInt8 in [127,0,1,64,76,52,4,127] {
                for field: UInt8 in 3...21 { s.send(set(field,value)) }
                s.send([0xb0,16,value,17,127-value])
                let audio = s.render(frames: 597)
                let bounded = audio.allSatisfy { $0.isFinite && abs($0) < 100000 }
                #expect(bounded, "type \(type) value \(value) at \(rate)")
            }
            let image = try s.snapshot()
            try s.restore(image)
            #expect(try s.snapshot() == image)
            s.send(patch(0) + [0xb0,120,0])
            #expect(peak(s.render(frames: 128)) == 0)
        }
    }
}

@Test func gsInsertCompressorSpansTwentyAttackTimesIncludingMaximum() throws {
    let s = try instrument(44100)
    for type in [0x0130, 0x0400, 0x0401, 0x0403, 0x0405] {
        let data = patch(type, edits: [(4, 127)]) + (type == 0x0130 ? [] : set(6, 1))
        let almost = play(s, data + set(3, 126))
        let maximum = play(s, data + set(3, 127))
        let matches = almost.elementsEqual(maximum)
        #expect(matches, "Compressor in \(type)")
        #expect(maximum.allSatisfy { $0.isFinite })
    }
    let base = patch(0x0130, edits: [(4, 127)])
    var previous = [Float]()
    var distinct = 0
    for value: UInt8 in 0...127 {
        let samples = play(s, base + set(3, value), 512)
        if !samples.elementsEqual(previous) { distinct += 1 }
        previous = samples
    }
    #expect(distinct == 20)
}

@Test func gsDelayKeepsTheFirstTapLinearAndBoundsOnlyTheRepeat() throws {
    // 25 ms is exactly 11 cycles at 440 Hz. With +98% feedback, every
    // recurrence reinforces the preceding one. Use an over-range first
    // tap as well as a quiet one to distinguish a return from a master clip.
    for layers in [1, 12] {
        let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)])
        let bank = try Fixture.bank(Fixture.sf2(zones: Array(repeating: zone, count: layers)))
        let s = try Synthesizer(soundFont: bank, sampleRate: 44000, configuration: .init(profile: .sc88Pro))
        s.setGain(1)
        let dry = play(s, [], 44000)
        if layers == 12 { #expect(peak(dry) > 1) }
        let setups: [(Int, UInt8, [(UInt8, UInt8)])] = [
            (0x150, 5, [(3,75), (4,75)]),
            (0x157, 6, [(3,75), (7,127), (8,0), (9,0)]),
            (0x161, 5, [(3,64), (6,75), (0x14,64)])
        ]
        for (type, address, settings) in setups {
            let d = patch(type, edits: settings + [(0x12,127)])
            let delayed = play(s, d + set(address,64), 44000)
            let high = play(s, d + set(address,113), 44000)
            #expect(delayed.prefix(2200).allSatisfy { $0 == 0 })
            #expect(delayed[2200..<4400].elementsEqual(dry.prefix(2200)))
            #expect(high.prefix(4400).elementsEqual(delayed.prefix(4400)))
            let repeatPeak = zip(high, delayed).map { abs($0 - $1) }.max()!
            #expect(repeatPeak > 0.95 && repeatPeak <= 1.25001)
        }
    }
}
