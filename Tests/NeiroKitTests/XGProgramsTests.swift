// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

// Independent selection matrix, MU100 Sound List pp. 5-7. Count the
// processing programs, excluding NO EFFECT and THRU. These tests exercise
// raw external messages and the public audio path, not internal flags.
private let halls: [Int] = [0x0100, 0x0101, 0x0200, 0x0201, 0x0202, 0x0300, 0x0301, 0x0400]
private let rooms = [0x1000, 0x1100, 0x1200, 0x1300]
private let chorus = [
    0x4100, 0x4101, 0x4102, 0x4108, 0x4200, 0x4201, 0x4202, 0x4208,
    0x4300, 0x4301, 0x4308, 0x4400, 0x5700, 0x4800,
]
private let dedicated = halls + chorus + [
    0x0500, 0x0600, 0x0700, 0x0800, 0x1400, 0x1401, 0x1402, 0x4500,
    0x4600, 0x4700, 0x4900, 0x4a00, 0x4b00, 0x4c00, 0x4d00, 0x4e00,
    0x5200, 0x5208, 0x5100, 0x5300, 0x5400,
]
private let variation = dedicated + rooms + [
    0x0900, 0x0901, 0x0a00, 0x0b00, 0x5800, 0x5600, 0x4808, 0x4901,
    0x4e01, 0x4e02, 0x5201, 0x5202, 0x5000, 0x5001, 0x5500, 0x5d00,
    0x5e00, 0x5f00, 0x5f01, 0x6000, 0x6001, 0x6100, 0x6101,
]

@Test func xgAllMU100MidiEffectSelectionsProcessAudio() throws {
    #expect(halls.count + rooms.count == 12 && chorus.count == 14)
    #expect(Set(dedicated).count == 43 && Set(variation).count == 70)
    let s = try Synthesizer(soundFont: Fixture.bank(), sampleRate: 8000, polyphony: 4)
    // Feed both sides at different levels. Cross Delay defaults to the
    // right input only and Voice Cancel attenuates a centered source.
    let note: [UInt8] = [0xb0, 10, 32, 0x90, 69, 122]
    let dry: [UInt8] = [0xb0, 91, 0, 93, 0]
    let wet = Wire.xg([8, 0, 0x11, 0])
    let frames = 8400
    s.send(Wire.xgOn + dry + note)
    let reference = s.render(frames: frames)
    for (n, types) in [dedicated, dedicated, variation, halls + rooms, chorus].enumerated() {
        let slot = UInt8(n)
        for code in types {
            let msb = UInt8(code >> 8), lsb = UInt8(code & 255)
            let command: [UInt8]
            switch n {
            case 0, 1: command = Wire.xg([3, slot, 0, msb, lsb]) + Wire.xg([3, slot, 12, 0])
            case 2: command = Wire.xg([2, 1, 64, msb, lsb]) + Wire.xg([2, 1, 0x5b, 0])
            case 3: command = Wire.xg([2, 1, 0, msb, lsb]) + wet + [0xb0, 91, 127]
            default: command = Wire.xg([2, 1, 32, msb, lsb]) + wet + [0xb0, 93, 127]
            }
            s.send(Wire.xgOn + dry + command + note)
            let out = s.render(frames: frames)
            let name = "slot \(slot), code 0x\(String(code, radix: 16))"
            #expect(out.allSatisfy { $0.isFinite }, "\(name)")
            #expect(max(peak(out), peak(out, channel: 1)) > 1e-6, "\(name)")
            let changed = !out.elementsEqual(reference)
            #expect(changed, "\(name)")
        }
    }
}
