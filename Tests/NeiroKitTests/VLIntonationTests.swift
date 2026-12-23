// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func instrument(_ profile: MIDIProfile = .xg, _ device: UInt8 = 0) throws -> Synthesizer {
    let layer = Fixture.Zone(generators: [(33, -32768), (34, -32768), (35, -32768),
                                          (38, 1200), (54, 1), (53, 0)])
    let bank = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(0, 73, "Flute"), Fixture.drum, Wire.patch(81 * 128 + 112, 73, "VL")
    ], zones: [layer]))
    return try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: 32,
                           configuration: .init(profile: profile, deviceNumber: device))
}

private func native(_ address: UInt8, _ changes: [UInt8], part: UInt8 = 0, id: UInt8 = 0x10) -> [UInt8] {
    [0xf0, 0x43, id, 0x57, 8, part, address] + changes + [0xf7]
}

private func targeted(_ address: UInt8, _ changes: [UInt8], _ part: UInt8 = 0) -> [UInt8] {
    changes.enumerated().flatMap { Wire.xg([8, part, address + UInt8($0.offset), $0.element]) }
}

private func play(_ part: UInt8 = 0, vl: Bool = true, key: UInt8 = 69) -> [UInt8] {
    var b = vl ? Wire.select(97, 113, 73, channel: part) : Wire.select(0, 0, 73, channel: part)
    b += [0xb0 | part, 91, 0, 93, 0, 0x90 | part, key, 100]
    return b
}

private let steps: [UInt8] = [78, 69, 83, 67, 53, 48, 60, 90, 127, 12, 0, 94]
private let envelope: [UInt8] = [32, 104, 91, 83]

@Test func vlNativePitchIgnoresPartButKeepsXGEditsLocal() throws {
    let a = try instrument(), b = try instrument()
    for part: UInt8 in [0, 3, 15] {
        a.reset()
        b.reset()
        a.send(native(0x41, steps, part: 7) + native(0x69, envelope, part: 2))
        b.send(targeted(0x41, steps, part) + targeted(0x69, envelope, part))
        a.send(play(part))
        b.send(play(part))
        let first = a.render(frames: 1408)
        #expect(first == b.render(frames: 1408))
        #expect((207...234).contains(frequency(first)))
        #expect(a.render(frames: 31_000) == b.render(frames: 31_000))
        let held = a.render(frames: 8192)
        #expect(held == b.render(frames: 8192))
        #expect(abs(frequency(held) - 440 * exp2(-52.0 / 1200)) < 1)
        a.send([0x80 | part, 69, 0])
        b.send([0x80 | part, 69, 0])
        #expect(a.render(frames: 16_384) == b.render(frames: 16_384))
    }
}

@Test func vlNativeScaleTunesAllTwelveKeysAndRetunesOnlyVLVoices() throws {
    let a = try instrument(), b = try instrument(), base = try instrument()
    for key: UInt8 in 60...71 {
        a.reset()
        b.reset()
        base.reset()
        a.send(play(key: key))
        b.send(play(key: key))
        base.send(play(key: key))
        #expect(a.render(frames: 71) == b.render(frames: 71))
        _ = base.render(frames: 71)
        a.send(native(0x41, steps))
        b.send(targeted(0x41, steps))
        let changed = a.render(frames: 2205)
        #expect(changed == b.render(frames: 2205))
        #expect(changed != base.render(frames: 2205))
    }
    a.reset()
    b.reset()
    a.send(play(vl: false))
    b.send(play(vl: false))
    #expect(a.render(frames: 129) == b.render(frames: 129))
    a.send(native(0x41, steps) + native(0x69, envelope))
    #expect(a.render(frames: 8192) == b.render(frames: 8192))
    a.send([0x80, 69, 0] + play(vl: false))
    b.send([0x80, 69, 0] + play(vl: false))
    #expect(a.render(frames: 4096) == b.render(frames: 4096))
}

@Test func vlNativeReleaseUsesTheSoundingToneAtDamping() throws {
    for controller: UInt8 in [64, 66, 123] {
        let a = try instrument(), b = try instrument(), base = try instrument()
        for s in [a, b, base] {
            s.send(play())
            _ = s.render(frames: 161)
            if controller != 123 { s.send([0xb0, controller, 127, 0x80, 69, 0]) }
            s.send(Wire.select(0, 0, 73))
        }
        a.send(native(0x6b, [96, 94]))
        b.send(targeted(0x6b, [96, 94]))
        for s in [a, b, base] { s.send([0xb0, controller, 0]) }
        let tail = a.render(frames: 8192)
        #expect(peak(tail) > 0)
        #expect(tail == b.render(frames: 8192))
        // CC66 did not hold a VL voice. Its release started before
        // the parameter edit. Neither spelling can alter that tail.
        let original = base.render(frames: 8192)
        if controller == 66 { #expect(tail == original) }
        else { #expect(tail != original) }
    }
}

@Test func vlNativePitchInterleavesWithXGAndPreservesLegacySnapshots() throws {
    let a = try instrument(), b = try instrument()
    let clean = try a.snapshot()
    let addressed = targeted(0x41, steps) + targeted(0x69, envelope)
    a.send(addressed)
    let legacy = try a.snapshot()
    try b.restore(legacy)
    a.send(play())
    b.send(play())
    #expect(a.render(frames: 2048) == b.render(frames: 2048))
    a.reset()
    a.send(native(0x41, steps) + native(0x69, envelope))
    let revised = try a.snapshot()
    #expect(revised != clean)
    try b.restore(revised)
    #expect(try b.snapshot() == revised)
    for s in [a, b] {
        s.send(targeted(0x4a, [64]) + targeted(0x69, [64]) + play())
        #expect(abs(frequency(s.render(frames: 4400)) - 440) < 1)
    }
    a.send(Wire.xgOn)
    #expect(try a.snapshot() == clean)
    a.send(native(0x69, envelope))
    a.send(Wire.xg([0, 0, 0x7f, 0]))
    #expect(try a.snapshot() == clean)
    b.reset()
    #expect(try b.snapshot() == clean)
}

@Test func vlNativePitchRejectsBadDeviceRangesAndModes() throws {
    for mode: MIDIProfile in [.xg, .gm, .sc88Pro, .xgLite, .xgLiteExtended] {
        let s = try instrument(mode, 5)
        let clean = try s.snapshot()
        s.send(native(0x41, steps) + native(0x69, envelope))
        s.send(native(0x41, steps, part: 16, id: 0x15))
        s.send(native(0x42, steps, id: 0x15) + native(0x6a, envelope, id: 0x15))
        s.send(native(0x40, [90, 100], id: 0x15) + native(0x68, [80, 91], id: 0x15))
        #expect(try s.snapshot() == clean)
        let valid = native(0x41, steps, id: 0x15) + native(0x69, envelope, id: 0x15)
        // VL70-m English List Book p. 31 and PLG100-VL p. 36 use 57h.
        // Keep the model identifier distinct from the user device number.
        var otherModel = native(0x41, steps, id: 0x15)
        otherModel[3] = 0x55
        s.send(otherModel, port: .b)
        #expect(try s.snapshot() == clean)
        s.send(valid, port: .b)
        #expect(try (s.snapshot() != clean) == (mode == .xg))
    }
}


private func block(_ data: [UInt8], part: UInt8 = 0) -> [UInt8] {
    let body: [UInt8] = [0, UInt8(data.count), 8, part, 0x30] + data
    let sum = body.reduce(0) { $0 + Int($1) }
    return [0xf0, 0x43, 0, 0x57] + body + [UInt8((-sum) & 127), 0xf7]
}

@Test func vlNativeCommonPartBlockValidatesBeforeApplyingPitch() throws {
    let a = try instrument(), b = try instrument()
    let before = try a.snapshot()
    var values = [UInt8](repeating: 0, count: 63)
    values[0x4d - 0x30] = 64
    values[0x5a - 0x30] = 64
    values.replaceSubrange(0x11...0x1c, with: steps)
    values.replaceSubrange(0x39...0x3c, with: envelope)
    for (address, bad): (Int, UInt8) in [(0x32, 2), (0x3d, 127), (0x40, 2), (0x4d, 39),
                                        (0x59, 96), (0x5a, 89), (0x67, 2)] {
        var wrong = values
        wrong[address - 0x30] = bad
        a.send(block(wrong))
        #expect(try a.snapshot() == before)
    }
    var otherModel = block(values)
    otherModel[3] = 0x55 // The model byte is outside the bulk checksum.
    a.send(otherModel)
    #expect(try a.snapshot() == before)
    var broken = block(values)
    broken[broken.count - 2] ^= 1
    a.send(broken)
    a.send(block(values, part: 16))
    a.send(block(Array(values.dropLast())))
    #expect(try a.snapshot() == before)
    let packet = block(values, part: 15)
    a.send(Array(packet.dropLast()))
    #expect(a.activeVoices == 0)
    a.send(0xf7)
    b.send(native(0x41, steps) + native(0x69, envelope))
    #expect(try a.snapshot() != before)
    #expect(try a.snapshot() == b.snapshot())
    a.send(play(1))
    b.send(play(1))
    let samples = a.render(frames: 4103)
    #expect(samples == b.render(frames: 4103))
    #expect(peak(samples) > 0)
}

private func scaling(_ address: UInt8, _ data: [UInt8], part: UInt8 = 0, id: UInt8 = 0x10) -> [UInt8] {
    [0xf0, 0x43, id, 0x57, 9, part, address] + data + [0xf7]
}

private func nativeBlock(_ high: UInt8, _ mid: UInt8, _ low: UInt8, _ data: [UInt8]) -> [UInt8] {
    let body: [UInt8] = [0, UInt8(data.count), high, mid, low] + data
    let checksum = (0 &- body.reduce(0, &+)) & 127
    return [0xf0, 0x43, 0, 0x57] + body + [checksum, 0xf7]
}

@Test func vlNativeLevelUsesOneSideOfThePlayedKey() throws {
    let s = try instrument()
    func note(_ key: UInt8, _ point: UInt8, _ depth: UInt8) -> [Float] {
        s.reset()
        s.send(scaling(0x17, [point, depth]) + play(3, key: key))
        return s.render(frames: 2_881)
    }
    for key: UInt8 in [45, 57, 69, 81, 93] {
        let reference = note(key, 60, 64)
        let full = peak(reference)
        try #require(full > 0)
        for depth: UInt8 in [0, 32, 64, 85, 127] {
            let scaled = note(key, 69, depth)
            let amount = max(0, (69 - Int(key)) * (Int(depth) - 64))
            if amount == 0 {
                #expect(scaled == reference)
            } else {
                let ratio = Double(peak(scaled) / full)
                let change = 20 * log10(ratio)
                let expected = -0.5 * Double(amount) / (depth < 64 ? 64 : 63)
                #expect(abs(change - expected) < 0.001)
            }
        }
    }
}

@Test func vlNativeCutoffMatchesASemitonePerKeyAtFullDepth() throws {
    let s = try instrument()
    func note(_ key: UInt8, _ edits: [UInt8]) -> [Float] {
        s.reset()
        let data = play(15, key: key)
        s.send(Array(data.dropLast(3)) + edits + Array(data.suffix(3)))
        return s.render(frames: 4_101)
    }
    for key: UInt8 in [57, 69, 81] {
        let unedited = note(key, [])
        for depth: UInt8 in [0, 64, 127] {
            let scale = scaling(0x19, [69, depth])
            let affected = depth == 0 ? key > 69 : depth == 127 && key < 69
            let x = note(key, scale)
            let y = note(key, Wire.xg([8, 15, 0x18, affected ? 52 : 64]))
            #expect(x == y)
            #expect((x != unedited) == affected)
        }
    }
}

@Test func vlNativeScalingFollowsHeldNotesAndWorksBeforeProgramSelection() throws {
    let s = try instrument(), plain = try instrument()
    let edit = scaling(0x17, [81, 127, 57, 0])
    for part: UInt8 in [0, 5, 15] {
        for vl in [false, true] {
            s.reset()
            plain.reset()
            s.send(play(part, vl: vl))
            plain.send(play(part, vl: vl))
            #expect(s.render(frames: 101) == plain.render(frames: 101))
            let change = vl ? Wire.select(0, 0, 73, channel: part) : Wire.select(97, 113, 73, channel: part)
            s.send(change + edit)
            plain.send(change)
            let a = s.render(frames: 4_400)
            let b = plain.render(frames: 4_400)
            #expect((a != b) == vl)
            if vl { #expect(peak(a) < 0.6 * peak(b)) }
        }
    }
    s.reset()
    plain.reset()
    s.send(edit + play(1))
    plain.send(play(1))
    #expect(s.render(frames: 441) != plain.render(frames: 441))
    s.send(Wire.xgOn + play(1))
    plain.send(Wire.xgOn + play(1))
    #expect(s.render(frames: 441) == plain.render(frames: 441))
}

@Test func vlNativeBendAndFilterDepthMatchPartEdits() throws {
    let a = try instrument(), b = try instrument()
    for part: UInt8 in [0, 2, 15] {
        for vl in [false, true] {
            a.reset()
            b.reset()
            let bend: [UInt8] = [0xe0 | part, 0, 0]
            a.send(native(0x70, [52, 96], part: 8) + play(part, vl: vl) + bend)
            b.send(targeted(0x70, [52, 96], part) + play(part, vl: vl) + bend)
            #expect(a.render(frames: 11_111) == b.render(frames: 11_111))
            let before = a.render(frames: 22_000)
            #expect(before == b.render(frames: 22_000))
            let hz = vl ? 220.0 : 440 * exp2(-2.0 / 12)
            #expect(abs(frequency(before) - hz) < 1)
            a.send(native(0x71, [64]) + native(0x70, [64]))
            b.send(targeted(0x70, [64, 64], part))
            #expect(a.render(frames: 4_400) == b.render(frames: 4_400))
        }
    }
}

@Test func vlNativeScalingDumpAndParameterMessagesAgree() throws {
    let a = try instrument(), b = try instrument()
    let scale: [UInt8] = [78, 123, 61, 21]
    let image = nativeBlock(9, 0, 0x17, scale + [2, 1])
    let depth = nativeBlock(8, 15, 0x70, [47, 100, 67, 32])
    a.send(image + depth)
    b.send(native(0x70, [47]) + native(0x71, [100]))
    for (i, value) in scale.enumerated() {
        b.send(scaling(0x17 + UInt8(i), [value]))
    }
    let state = try a.snapshot()
    #expect(try b.snapshot() == state)
    let restored = try instrument(.gm)
    try restored.restore(state)
    #expect(try restored.snapshot() == state)
    for part: UInt8 in [0, 5, 15] {
        let bytes = play(part, key: 67) + [0xe0 | part, 0, 12]
        a.send(bytes)
        restored.send(bytes)
        #expect(a.render(frames: 2_053) == restored.render(frames: 2_053))
        try a.restore(state)
        try restored.restore(state)
    }
    a.send(play() + [0xe0, 0, 12])
    b.send(play() + [0xe0, 0, 12])
    let whole = a.render(frames: 7_021)
    var split: [Float] = []
    for length in [1, 15, 16, 17, 64, 2048, 4860] { split += b.render(frames: length) }
    #expect(whole == split)
}

@Test func vlNativeScalingRejectsIncompleteEditsAndOtherModels() throws {
    let a = try instrument()
    let clean = try a.snapshot()
    let scale: [UInt8] = [78, 123, 61, 21]
    var packed = nativeBlock(9, 0, 0x17, scale + [0, 0])
    packed[packed.count - 2] ^= 1
    let invalid = [
        packed, nativeBlock(9, 0, 0x17, scale), nativeBlock(9, 1, 0x17, scale + [0, 0]),
        nativeBlock(8, 0, 0x70, [89, 80, 64, 64]), nativeBlock(8, 16, 0x70, [40, 20, 0, 0]),
        nativeBlock(8, 0, 0x70, [52, 75]), native(0x70, [39, 90]), native(0x71, [0, 0]),
        native(0x70, [41, 40, 63]), native(0x70, [52], part: 16), native(0x70, [52], id: 0x11),
        scaling(0x17, scale, part: 1), scaling(0x17, scale, id: 0x11), scaling(0x17, scale + [0]),
        scaling(0x16, scale), scaling(0x1a, [20, 30]), Wire.xg([9, 0, 0x18, 127])
    ]
    for bytes in invalid {
        a.send(bytes)
        #expect(try a.snapshot() == clean)
    }
    for mode: MIDIProfile in [.gm, .sc88Pro, .xgLite, .xgLiteExtended] {
        let s = try instrument(mode)
        let before = try s.snapshot()
        s.send(scaling(0x17, scale) + native(0x70, [41, 0]))
        s.send(nativeBlock(9, 0, 0x17, scale + [0, 0]) + nativeBlock(8, 0, 0x70, [52, 0, 0, 0]))
        #expect(try s.snapshot() == before)
    }
}

@Test func vlNativeLowerBendKeepsAnIdenticalEffectiveRangeSampleExact() throws {
    let automatic = try instrument(), explicit = try instrument(), asymmetric = try instrument()
    let widths: [UInt8] = [0, 1, 2, 5, 7, 11, 12, 24]
    let cases = widths.map { ($0, false) } + [(2, true), (12, true)]
    for (width, withEdits) in cases {
        automatic.reset()
        explicit.reset()
        asymmetric.reset()
        let range: [UInt8] = [0xb0, 101, 0, 100, 0, 6, width, 38, 0]
        let target = UInt8(64 - Int(width))
        // A common-part dump can set the usual bend range alongside a
        // non-neutral filter depth. Keep the RPN-only route independent.
        let depth: UInt8 = withEdits ? 102 : 64
        let common = nativeBlock(8, 0, 0x70, [target, depth, 64, 64])
        if withEdits { automatic.send(targeted(0x71, [depth])) }
        automatic.send(range + play())
        explicit.send(range + common + play())
        let part = targeted(0x70, withEdits ? [target, depth] : [target])
        asymmetric.send([0xb0, 101, 0, 100, 0, 6, 9, 38, 37] + part + play())
        var different = 0
        for i in 0..<97 {
            if withEdits && i == 17 {
                let values: [UInt8] = [79, 127, 57, 0]
                automatic.send(scaling(0x17, values))
                explicit.send(nativeBlock(9, 0, 0x17, values + [0, 0]))
                asymmetric.send(scaling(0x17, values))
            }
            let bend = (i * 37 + 1) % 8192
            let wheel: [UInt8] = [0xe0, UInt8(bend & 127), UInt8(bend >> 7)]
            automatic.send(wheel)
            explicit.send(wheel)
            asymmetric.send(wheel)
            let a = automatic.render(frames: 193)
            let b = explicit.render(frames: 193)
            let c = asymmetric.render(frames: 193)
            if a != b || b != c { different += 1 }
        }
        #expect(different == 0, "Equivalent bend range of \(width) semitones, additional edits: \(withEdits)")
        // Changing the RPN later must leave the explicit low range in force.
        let next: UInt8 = width == 24 ? 23 : width + 1
        automatic.send([0xb0, 6, next, 38, 50, 0xe0, 0, 0])
        explicit.send([0xb0, 6, next, 38, 50, 0xe0, 0, 0])
        asymmetric.send([0xe0, 0, 0])
        let held = explicit.render(frames: 3_000)
        #expect(held == asymmetric.render(frames: 3_000))
        #expect(held != automatic.render(frames: 3_000))
    }
}
