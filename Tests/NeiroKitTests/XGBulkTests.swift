// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func synth(_ profile: MIDIProfile = .xg, device: UInt8 = 0) throws -> Synthesizer {
    try Synthesizer(soundFont: Wire.combined(), configuration: .init(profile: profile, deviceNumber: device))
}

private func dump(_ address: [UInt8], _ data: [UInt8], device: UInt8 = 0) -> [UInt8] {
    let body = [UInt8(data.count >> 7), UInt8(data.count & 127)] + address + data
    let sum = body.reduce(0) { $0 + Int($1) }
    return [0xf0, 0x43, device, 0x4c] + body + [UInt8((128 - sum % 128) % 128), 0xf7]
}

private let multiPart: [UInt8] = [
    2, 0, 0, 1, 17, 1, 1, 0, 70, 7, 11, 89, 68, 69, 55, 9, 119, 111, 29, 31, 37,
    61, 65, 62, 63, 65, 60, 59, 66, 64, 64, 64, 10, 0, 0, 68, 64, 64, 0, 0, 0
]
private let equalizer: [UInt8] = [2, 67, 12, 7, 1, 63, 28, 7, 0, 68, 34, 6, 0, 59, 46, 7, 0, 70, 52, 7, 0]
private let drum: [UInt8] = [69, 70, 94, 3, 60, 75, 40, 10, 1, 0, 1, 65, 62, 73, 63, 60]

@Test func xgBulkSystemUsesTheBulkDeviceNumberAndWaitsForEOX() throws {
    let s = try synth(device: 2)
    let mute: [UInt8] = [0xf0, 0x43, 2, 0x4c, 0, 7, 0, 0, 0, 0, 4, 0, 0, 0, 0, 64, 0x35, 0xf7]
    #expect(mute == dump([0, 0, 0], [0, 4, 0, 0, 0, 0, 64], device: 2))
    s.send([0x90, 69, 127])
    s.send(Array(mute.dropLast()), port: .b)
    #expect(peak(s.render(frames: 512)) > 0)
    s.send(0xf7, port: .b)
    #expect(peak(s.render(frames: 512)) == 0)
}

@Test func xgBulkAgreesWithIndividualEditsForTenBlockTypes() throws {
    let bulk = try synth(), reference = try synth()
    var second = [UInt8](repeating: 64, count: 0x3f)
    for i in 0...16 { second[i] = i == 2 ? 0 : 1 }
    second[0x41 - 0x30] = 70
    second[0x67 - 0x30] = 1
    second[0x69 - 0x30] = 101
    second[0x6a - 0x30] = 77
    second[0x6b - 0x30] = 0
    second[0x6c - 0x30] = 32
    second[0x68 - 0x30] = 33
    second[0x6d - 0x30] = 12
    second[0x6e - 0x30] = 126
    let variation: [UInt8] = [7, 0, 1, 4, 0, 96, 2, 3, 0, 98, 0, 7, 3, 32, 3, 0, 0, 65, 0, 0, 0, 63,
                              70, 60, 22, 30, 1, 127, 64, 64, 64, 64, 64]
    let blocks: [([UInt8], [UInt8], [Int])] = [
        ([0, 0, 0], [0, 4, 2, 0, 118, 13, 66], [4]),
        ([2, 1, 0], [2, 0, 28, 6, 10, 5, 0, 0, 0, 0, 0, 0, 88, 27], [2]),
        ([2, 1, 16], [38, 0, 53, 9, 104, 0], []),
        ([2, 1, 32], [66, 0, 20, 12, 46, 0, 0, 0, 0, 0, 0, 0, 71, 40, 32], [2]),
        ([2, 1, 48], [35, 69, 23, 0, 1, 0], []),
        ([2, 1, 64], variation, Array(repeating: 2, count: 11)),
        ([2, 64, 0], equalizer, []),
        ([8, 0, 0], multiPart, Array(repeating: 1, count: 9) + [2]),
        ([8, 0, 48], second, []),
        ([0x30, 69, 0], drum, [])
    ]
    for (address, data, widths) in blocks {
        let before = try bulk.snapshot()
        bulk.send(dump(address, data))
        if address == [8, 0, 0] { reference.send(Wire.xg([8, 0, 7, data[7]])) }
        var i = 0, field = 0
        while i < data.count {
            let width = field < widths.count ? widths[field] : 1
            if address != [8, 0, 0] || i != 7 {
                let current = [address[0], address[1], address[2] + UInt8(i)]
                reference.send(Wire.xg(current + data[i..<(i + width)]))
            }
            i += width
            field += 1
        }
        let after = try bulk.snapshot()
        #expect(before != after, "Unchanged block \(address)")
        #expect(try after.elementsEqual(reference.snapshot()), "Different settings at \(address)")
    }
    for s in [bulk, reference] {
        s.send([0x91, 60, 106, 63, 99, 0xc1, 2], port: .b)
        s.send([0x99, 69, 110])
    }
    let expected = reference.render(frames: 4000)
    #expect(peak(expected) > 0)
    #expect(bulk.render(frames: 4000).elementsEqual(expected))
}

@Test func xgBulkRejectsIncompleteForeignAndMalformedBlocksWithoutPartialEdits() throws {
    let s = try synth()
    let original = try s.snapshot()
    var badSum = dump([2, 64, 0], equalizer)
    badSum[10] ^= 1
    var wrongCount = dump([8, 0, 0], multiPart)
    wrongCount[5] -= 1
    wrongCount[9] += 1 // checksum still balances
    var badPart = multiPart
    badPart[0x23] = 127
    var badDrum = drum
    badDrum[10] = 9
    var badEQ = equalizer
    badEQ[20] = 2
    for message in [badSum, wrongCount, dump([8, 0, 0], badPart), dump([0x31, 60, 0], badDrum),
                    dump([2, 64, 0], badEQ), dump([2, 64, 1], equalizer), dump([2, 64, 0], equalizer, device: 1),
                    dump([0, 0, 0], [0, 4, 0, 0, 0, 0, 127]), dump([0, 0, 0], [0, 4, 0, 0, 0, 0]),
                    dump([8, 32, 0], multiPart), dump([0, 0, 0x7e], [0])] {
        s.send(message)
        #expect(try original.elementsEqual(s.snapshot()))
    }
    for profile in [MIDIProfile.xgLite, .xgLiteExtended, .gm, .sc88Pro, .automatic] {
        let other = try synth(profile)
        let before = try other.snapshot()
        other.send(dump([0, 0, 0], [0, 4, 0, 0, 0, 0, 64]))
        #expect(try before.elementsEqual(other.snapshot()))
    }
}

@Test func xgBulkInsertionBlocksUseTheApplicableParameterWidth() throws {
    let a = try synth(), b = try synth()
    let short: [UInt8] = [0x49, 0, 90, 32, 54, 50, 71, 0, 24, 65, 26, 80, 0, 62, 54, 90, 32, 120]
    var delay = short
    delay[0] = 6
    let wide: [UInt8] = [1, 24, 2, 3, 12, 60, 17, 5, 0, 69, 0, 7, 0, 0, 0, 0, 0, 0, 0, 68]
    let extended: [UInt8] = [0, 0, 22, 68, 45, 52]
    for (slot, settings): (UInt8, [UInt8]) in [(0, short), (1, delay)] {
        a.send(dump([3, slot, 0], settings))
        b.send(Wire.xg([3, slot, 0, settings[0], settings[1]]))
        for i in (slot == 0 ? 2 : 12)...17 { b.send(Wire.xg([3, slot, UInt8(i), settings[i]])) }
        #expect(try a.snapshot() == b.snapshot())
        a.send(dump([3, slot, 0x30], wide))
        if slot == 1 {
            for i in stride(from: 0, to: 20, by: 2) {
                b.send(Wire.xg([3, slot, 0x30 + UInt8(i), wide[i], wide[i + 1]]))
            }
        }
        #expect(try a.snapshot() == b.snapshot())
    }
    for prefix: [UInt8] in [[3, 1, 0x20], [2, 1, 0x70]] {
        a.send(dump(prefix, extended))
        for i in extended.indices { b.send(Wire.xg([prefix[0], prefix[1], prefix[2] + UInt8(i), extended[i]])) }
        #expect(try a.snapshot() == b.snapshot())
    }
    let before = try a.snapshot()
    delay[12] = 63
    a.send(dump([3, 0, 0], delay) + dump([3, 1, 0], Array(short.dropLast())))
    #expect(try a.snapshot() == before)
}

@Test func xgBulkVoiceEQAndDrumFilterBlocksAreValidatedBeforeApplication() throws {
    let bulk = try synth(), ref = try synth()
    let blocks: [([UInt8], [UInt8], [Int])] = [
        ([8, 2, 0x70], [0, 0, 100, 43], [2, 3]),
        ([8, 2, 0x74], [0, 0, 29, 56] + Array(repeating: 0, count: 8), [2, 3]),
        ([10, 2, 0x20], [112, 0], [0]),
        ([0x33, 91, 0x20], [112, 14, 0, 0, 6, 58] + Array(repeating: 0, count: 8), [0, 1, 4, 5]),
        ([0x33, 91, 0x50], [89, 0], [0]),
        ([0x31, 13, 0x60], [48, 80], [0, 1])
    ]
    for (address, data, offsets) in blocks {
        let before = try bulk.snapshot()
        bulk.send(dump(address, data))
        for i in offsets {
            ref.send(Wire.xg([address[0], address[1], address[2] + UInt8(i), data[i]]))
        }
        #expect(try bulk.snapshot() != before)
        #expect(try bulk.snapshot() == ref.snapshot())
    }
    let finished = try bulk.snapshot()
    bulk.send(dump([8, 2, 0x74], [0, 0, 21, 63] + Array(repeating: 0, count: 8)))
    bulk.send(dump([0x33, 91, 0x20], [81, 76, 0, 0, 41, 56] + Array(repeating: 0, count: 8)))
    bulk.send(dump([8, 2, 0x70], [0, 0, 110]))
    bulk.send(dump([0x31, 92, 0x50], [88, 0]))
    bulk.send(dump([0x31, 13, 0x60], [65, 47]))
    bulk.send(dump([0x31, 13, 0x60], [81, 64]))
    bulk.send(dump([0x31, 13, 0x60], [80]))
    #expect(try bulk.snapshot() == finished)
}

@Test func xgBulkRecognizesVLLowBendAndFilterEGWithTheTwoGains() throws {
    let s = try synth(), ref = try synth()
    let data: [UInt8] = [52, 88, 67, 72]
    s.send(dump([8, 0, 0x70], data))
    for i in data.indices { ref.send(Wire.xg([8, 0, 0x70 + UInt8(i), data[i]])) }
    #expect(try s.snapshot() == ref.snapshot())
    // A MU100 dump can have two zero filler bytes before the gains.
    s.send(dump([8, 0, 0x70], [0, 0, 67, 72]))
    #expect(try s.snapshot() == ref.snapshot())
}

@Test func xgBulkDrumProgramAlsoUpdatesEveryAttachedPartAfterValidation() throws {
    let s = try synth()
    var patch = multiPart
    patch[1] = 127
    patch[3] = 25
    patch[7] = 2
    let change = dump([8, 1, 0], patch)
    patch[10] = 16
    s.send(Wire.xg([0x30, 38, 2, 0]))
    let initial = try s.snapshot()
    s.send(dump([8, 1, 0], patch))
    #expect(try s.snapshot() == initial)
    s.send(change)
    #expect(s.selection(channel: 9)?.target?.program == 104)
    #expect(s.selection(channel: 1)?.target == s.selection(channel: 9)?.target)
    s.send([0x99, 38, 127])
    #expect(peak(s.render(frames: 1024)) > 0.01)
}

@Test func xgBulkReserveValidatesTheWholePartBeforeChangingItsAllocation() throws {
    let s = try synth()
    let before = try s.snapshot()
    var patch = multiPart
    patch[0] = 7
    s.send(dump([8, 0, 0], patch))
    #expect(try s.snapshot() == before)
    patch[0] = 6
    patch[0x23] = 89
    s.send(dump([8, 0, 0], patch))
    #expect(try s.snapshot() == before)
    patch[0x23] = 66
    s.send(dump([8, 0, 0], patch))
    let after = try s.snapshot()
    try #require(after.count > before.count + 32)
    #expect(after[after.count - 32] == 6)
}

@Test func xgSystemDumpDoesNotReplaceTheMidiTuningReference() throws {
    let s = try synth()
    s.send([0xf0, 0x43, 0x10, 0x27, 0x30, 0, 0, 10, 7, 12, 0xf7])
    let reference = try s.snapshot()
    s.send(dump([0, 0, 0], [0, 3, 4, 0, 127, 0, 64]))
    #expect(try s.snapshot() != reference)
    s.send(Wire.xgOn)
    #expect(try s.snapshot() == reference)
}

@Test func vlBulkControllersAreAtomicAndUseTheXGPartNumber() throws {
    let s = try synth()
    let base: [UInt8] = [1, 0, 0]
    var data = base
    var events: [UInt8] = []
    for i in 0..<10 {
        let input = UInt8(89 + i)
        let depth = UInt8(127 - i)
        data += [input, depth]
        events += Wire.xg([9, 15, UInt8(3 + 2 * i), input])
        events += Wire.xg([9, 15, UInt8(4 + 2 * i), depth])
    }
    let empty = try s.snapshot()
    let good = dump([9, 15, 0], data)
    var badSource = data
    badSource[21] = 99
    var badAssign = data
    badAssign[0] = 2
    var badCheck = good
    badCheck[badCheck.count - 2] ^= 1
    for invalid in [badCheck, dump([9, 15, 0], badSource), dump([9, 15, 0], badAssign),
                    dump([9, 16, 0], data), dump([9, 15, 1], data), dump([9, 15, 0], Array(data.dropLast())),
                    dump([9, 15, 0], data + [1]), dump([9, 15, 0], data, device: 2)] {
        s.send(invalid)
        #expect(try s.snapshot() == empty)
    }
    s.send(good)
    let reference = try synth()
    reference.send(events)
    #expect(try s.snapshot() == reference.snapshot())
    #expect(try s.snapshot() != empty)
    s.send(dump([9, 15, 0], base + Array(repeating: [UInt8(0), 64], count: 10).flatMap { $0 }))
    #expect(try s.snapshot() == empty)
}

@Test func xgExternalInputNumbersRoundTripInAllThreeBulkBlocks() throws {
    let a = try synth(), b = try synth()
    for slot: UInt8 in 0...2 {
        let insert = slot < 2
        let prefix: [UInt8] = insert ? [3, slot, 0] : [2, 1, 0x40]
        let field: [UInt8] = insert ? [3, slot, 12] : [2, 1, 0x5b]
        let offset = insert ? 12 : 27
        var data: [UInt8] = insert
            ? [0x49, 0, 90, 32, 54, 50, 71, 0, 24, 65, 26, 80, 0, 62, 54, 90, 32, 120]
            : [7, 0, 1, 4, 0, 96, 2, 3, 0, 98, 0, 7, 3, 32, 3, 0, 0, 65, 0, 0, 0, 63,
               70, 60, 22, 30, 0, 0, 64, 64, 64, 64, 64]
        a.reset()
        b.reset()
        b.send(dump(prefix, data))
        let connected = try b.snapshot()
        for number: UInt8 in [64, 65] {
            data[offset] = number
            a.send(dump(prefix, data))
            b.send(Wire.xg(field + [number]))
            let external = try a.snapshot()
            #expect(external != connected)
            #expect(try b.snapshot() == external)
            try a.restore(external)
            a.send(Wire.xg(field + [0]))
            #expect(try a.snapshot() == connected)
            data[offset] = 66
            a.send(dump(prefix, data))
            #expect(try a.snapshot() == connected)
        }
    }
}
