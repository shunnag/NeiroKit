// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private let lofi = Wire.xg([2, 1, 64, 0x5e, 0])
private let insert = lofi + Wire.xg([2, 1, 0x5b, 0])
private let note: [UInt8] = [0xb0, 91, 0, 93, 0, 10, 0, 0x90, 69, 125]

private func parameter(_ id: UInt8, _ value: UInt8) -> [UInt8] {
    if id > 10 { return Wire.xg([2, 1, 0x70 + (id - 11), value]) }
    return Wire.xg([2, 1, 64 + id * 2, 0, value])
}

private let plain = parameter(2, 127) + parameter(4, 60) + parameter(5, 0)
    + parameter(7, 0) + parameter(8, 0)

@Test func xgLoFiRunsOnTheDeviceClockAtAllOutputRates() throws {
    let bank = try Fixture.bank()
    for rate in [8000, 44_100, 48_000, 96_000, 192_000] {
        let s = try Synthesizer(soundFont: bank, sampleRate: rate)
        for code: UInt8 in [0, 1, 3, 127] {
            s.send(Wire.xgOn + insert + plain + parameter(1, code) + note)
            let output = s.render(frames: 5000)
            var changes = 0, misplaced = 0
            for frame in 1..<5000 where output[frame * 2] != output[frame * 2 - 2] {
                changes += 1
                let n = rate * (Int(code) + 1)
                if n > 44_100 && 44_100 * (frame - 1) / n == 44_100 * frame / n { misplaced += 1 }
            }
            #expect(changes > 4 && misplaced == 0)
            #expect(peak(output, channel: 1) == 0)
        }
    }
}

@Test func xgLoFiWordLengthBitAssignmentAndModeShapeTheSignal() throws {
    let s = try Fixture.synth()
    func play(_ cmd: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + insert + plain + cmd + note)
        return s.render(frames: 2048)
    }
    let reference = play([])
    #expect(Set(play(parameter(2, 25))).count < Set(reference).count)
    #expect(Set(play(parameter(2, 25) + parameter(7, 6))).count < Set(play(parameter(2, 25))).count)
    #expect(abs(peak(play(parameter(3, 12))) / peak(reference) - 1.99526) < 0.001)
    let mono = play(parameter(15, 0))
    #expect(peak(mono) == peak(mono, channel: 1) && peak(mono) > 0)
    let options = (0...5).map { play(parameter(5, UInt8($0))) }
    #expect(Set(options).count == options.count)
    s.send(Wire.xgOn + note)
    let dry = s.render(frames: 2048)
    #expect(play(parameter(10, 1)).elementsEqual(dry))
    #expect(play(parameter(8, 2) + parameter(6, 9)).elementsEqual(reference))
}

@Test func xgLoFiAcceptsSystemVariationReturnAndDrumControllers() throws {
    // Recreate just the control settings from a system Lo-Fi variation.
    let s = try Fixture.synth()
    let program = Wire.xgOn + lofi + parameter(1, 1) + parameter(2, 90) + parameter(5, 2)
    let system = Wire.xg([2, 1, 0x5a, 1]) + Wire.xg([2, 1, 0x58, 40])
    let dryOff = Wire.xg([8, 9, 0x11, 0])
    s.send(program + system + dryOff)
    let saved = try s.snapshot()
    s.send([0xb9, 91, 0, 94, 127, 0x99, 69, 127])
    let sent = s.render(frames: 6500)
    #expect(peak(sent) > 0.01)
    try s.restore(saved)
    s.send([0xb9, 91, 0, 94, 0, 0x99, 69, 127])
    #expect(s.render(frames: 6500).allSatisfy { $0 == 0 })
    try s.restore(saved)
    s.send([0xb9, 91, 0, 94, 127, 0x99, 69, 127])
    let actual = [3, 18, 677, 911, 16, 4875].flatMap { s.render(frames: $0) }
    #expect(actual.elementsEqual(sent))
}

@Test func xgLoFiNeverReplacesADedicatedInsertionSlot() throws {
    let s = try Fixture.synth()
    s.send(Wire.xgOn + note)
    let reference = s.render(frames: 500)
    for slot: UInt8 in [0, 1] {
        s.send(Wire.xgOn + Wire.xg([3, slot, 0, 0x5e, 0]) + Wire.xg([3, slot, 12, 0]) + note)
        #expect(s.render(frames: 500).elementsEqual(reference))
    }
}
