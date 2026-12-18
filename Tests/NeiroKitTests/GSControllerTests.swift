// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func edit(_ address: UInt8, _ value: UInt8) -> [UInt8] {
    Wire.gs([0x40, 0x21, address, value])
}

private func assign(_ address: UInt8, _ cc: UInt8) -> [UInt8] {
    Wire.gs([0x40, 0x11, address, cc])
}

private let note: [UInt8] = [0xb0, 91, 0, 0x90, 69, 120]
private let sources: [([UInt8], [UInt8])] = [
    ([0xb0, 1, 127], [0xb0, 1, 0]), ([0xe0, 127, 127], [0xe0, 0, 64]),
    ([0xd0, 127], [0xd0, 0]), ([0xa0, 69, 127], [0xa0, 69, 0]),
    ([0xb0, 16, 127], [0xb0, 16, 0]), ([0xb0, 17, 127], [0xb0, 17, 0])
]

@Test func gsSixSourcesRetuneHeldNotesAndRememberTheirState() throws {
    let s = try Fixture.synth()
    for (i, input) in sources.enumerated() {
        let offset = UInt8(i * 16)
        s.send(Wire.gsReset + edit(4, 0) + edit(offset, 76) + note)
        #expect(abs(frequency(s.render(frames: 2048)) - 440) < 1)
        s.send(input.0)
        #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
        let saved = try s.snapshot()
        s.reset()
        try s.restore(saved)
        #expect(try s.snapshot() == saved)
        s.send(note)
        #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
        s.send(input.1)
        #expect(abs(frequency(s.render(frames: 2048)) - 440) < 1)
    }
}

@Test func gsSourcesRespectTheKeyAndRxSwitchesAndReset() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset + edit(0x32, 0) + note)
    s.send([0xa0, 70, 127])
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send([0xa0, 69, 127])
    #expect(peak(s.render(frames: 512)) == 0)
    s.send([0xb0, 121, 0])
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send([0xa0, 69, 127])
    #expect(peak(s.render(frames: 512)) == 0)
    s.send(Wire.gsReset + edit(0x22, 0) + assign(0x04, 0) + note + [0xd0, 127])
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send(assign(0x04, 1) + [0xd0, 127])
    #expect(peak(s.render(frames: 512)) == 0)
    s.send(Wire.gsReset + note + [0xd0, 127])
    #expect(peak(s.render(frames: 512)) > 0.01)
}

@Test func gsAssignsControllersAndRetainsTheirOriginalMeaning() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset + assign(0x1f, 5) + edit(0x40, 52) + note)
    s.send([0xb0, 5, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(assign(0x1f, 23))
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send([0xb0, 23, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send(assign(0x20, 23) + edit(0x50, 76))
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send(assign(0x20, 11) + [0xb0, 11, 0])
    #expect(peak(s.render(frames: 512)) == 0)
}

@Test func gsMatrixAllSixtySixDestinationsAffectTheSound() throws {
    let s = try Fixture.synth()
    for (index, input) in sources.enumerated() {
        let base = UInt8(index * 16)
        let neutral = Wire.gsReset + edit(4, 0) + edit(0x10, 64)
        for column: UInt8 in 0...10 {
            var settings = neutral
            // The two rate controls need an audible destination.
            if column == 3 || column == 7 { settings += edit(base + column + 1, 60) }
            let value: UInt8 = column == 0 ? 69 : (column == 1 || column == 2 ? 0 : 127)
            s.send(settings + note + input.0)
            let reference = s.render(frames: 8192)
            s.send(settings + edit(base + column, value) + note + input.0)
            let actual = s.render(frames: 8192)
            #expect(peak(reference) > 0.01)
            #expect(actual.allSatisfy { $0.isFinite })
            #expect(!actual.elementsEqual(reference), "Source \(index), column \(column)")
        }
    }
}

@Test func gsBendRangeSharesTheRPNAndUsesBothBendExtremes() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset + edit(0x10, 76) + note + [0xe0, 0, 0])
    #expect(abs(frequency(s.render(frames: 4096)) - 220) < 1)
    s.send([0xe0, 127, 127, 0xb0, 101, 0, 100, 0, 6, 0, 38, 50])
    #expect(abs(frequency(s.render(frames: 4096)) - 452.89) < 1)
    s.send(edit(0x10, 88))
    #expect(abs(frequency(s.render(frames: 4096)) - 1760) < 1)
    s.send([0xe0, 0, 0])
    #expect(abs(frequency(s.render(frames: 8192)) - 110) < 1)
    s.send(edit(0x10, 63) + edit(0x10, 89))
    #expect(abs(frequency(s.render(frames: 8192)) - 110) < 1)
}

@Test func gsLFORenderingRetainsExactPhaseAcrossDifferentHostBlocks() throws {
    let s = try Fixture.synth()
    let patch = edit(0x04, 64) + edit(0x05, 113) + edit(0x06, 63) +
        edit(0x08, 44) + edit(0x09, 71) + edit(0x0a, 97)
    func play(_ blocks: [Int]) -> [Float] {
        s.send(Wire.gsReset + patch + note + [0xb0, 1, 127])
        var output: [Float] = []
        for amount: UInt8 in [64, 71, 127, 0, 54, 64] {
            s.send(edit(0x03, amount) + edit(0x07, 127 - amount))
            for count in blocks { output += s.render(frames: count) }
        }
        return output
    }
    let expected = play([2017])
    #expect(peak(expected) > 0.01)
    #expect(expected.elementsEqual(play([1, 12, 3, 17, 31, 64, 76, 1813])))
    #expect(expected.elementsEqual(play([Int](repeating: 1, count: 2017))))
}

@Test func gsPartControlsUseGroupAndPartAddressesAndIgnoreInvalidEdits() throws {
    let s = try Fixture.synth()
    s.send(Wire.gsReset)
    let before = try s.snapshot()
    for address: UInt8 in [0x0b, 0x1c, 0x2d, 0x3e, 0x4f, 0x5b, 0x60, 0x7f] {
        s.send(edit(address, 0))
    }
    s.send(assign(0x1f, 96) + assign(0x20, 127) + edit(0, 39) + edit(0x50, 89))
    s.send(Wire.gs([0x40, 0x21, 0x20, 76, 0]))
    #expect(try s.snapshot() == before)
    s.send(Wire.gs([0x50, 0x21, 0x20, 76]))
    s.send(note + [0xd0, 127])
    #expect(abs(frequency(s.render(frames: 4096)) - 440) < 1)
    s.send([0xb0, 120, 0])
    s.send(note + [0xd0, 127], port: .b)
    #expect(abs(frequency(s.render(frames: 4096)) - 880) < 1)
    s.send(Wire.xgOn)
    let xg = try s.snapshot()
    s.send(edit(0x40, 76) + assign(0x20, 5))
    #expect(try s.snapshot() == xg)
}
