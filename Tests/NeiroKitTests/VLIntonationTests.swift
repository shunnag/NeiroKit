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
        #expect(tail != base.render(frames: 8192))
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
