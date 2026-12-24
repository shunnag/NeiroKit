// SPDX-License-Identifier: MIT
import Darwin

// PLG100-VL MIDI Data Format, table 3. A native 57h system edit
// addresses all VL parts. Ordinary XG and SoundFont CCs stay intact.
struct VLSystem: Equatable {
    static let start = 0x0b, count = 13
    private(set) var data = SIMD16<UInt8>(0, 64, 0, 0, 0, 0, 48, 80, 42, 27, 80, 37, 101, 0, 0, 0)

    mutating func set(_ address: Int, _ value: Int) -> Bool {
        switch address {
        case 0x0b, 0x0d...0x0f: guard value <= 1 else { return false }
        case 0x0c: guard (48...80).contains(value) else { return false }
        case 0x10: guard value <= 2 else { return false }
        case 0x11...0x17: break
        default: return false
        }
        data[address - Self.start] = UInt8(value)
        return true
    }

    mutating func systemOn() {
        if data[2] == 0 { data[4] = 0 }
        if data[3] == 0 {
            data[0] = 0
            data[1] = 64
            data[5] = 0
        }
    }

    // A WX in tight-lip mode sends -16 to +32 around the wheel
    // center. Preserve the 14-bit input until the expanded endpoints.
    func bend(_ raw: Int) -> Int {
        if data[4] == 0 { return raw }
        let d = raw - 8192
        return d < 0 ? max(0, 8192 + d * 4) : min(16_383, 8192 + d * 2)
    }

    var usesBreathCC: Bool { data[5] == 0 && data[0] == 0 }
    var touch: Bool { data[5] == 2 }

    // The PLG table specifies the parameter ranges, not the transfer
    // functions. Use a centered gain with an offset at velocity 64.
    private func scaled(_ velocity: Float, _ i: Int) -> Float {
        let x = Float(data[i + 1]).plusProduct(velocity * 127 - 64, Float(data[i]) / 64)
        return x.clamped(0, 127) / 127
    }

    func breath(_ ch: Channel, _ velocity: Float, _ attack: Bool) -> Float {
        if data[5] == 0 {
            let raw = data[0] == 1 ? ch.cc[11] : ch.cc[2]
            if data[0] == 0 && raw == 0 && ch.vlControls.zeroes & VLControls.flag(2) == 0 { return 1 }
            let x = Float(raw) / 127
            // Soft to hard with fixed endpoints and a linear center.
            let curve = Float(Int(data[1]) - 64) / 16
            return x.plusProduct(-curve, x * (1 - x))
        }
        if !touch || attack { return scaled(velocity, 6) }
        let lo = scaled(velocity, 9), hi = scaled(velocity, 11)
        return lo.plusProduct(hi - lo, Float(ch.aftertouch) / 127)
    }

    // Approximate the handover using the 18 ms to 4.43 s range
    // documented for the related VL Version 2 Touch EG (p. 59).
    func touchFrames(_ rate: Double) -> UInt64 {
        UInt64((rate * 0.018 * exp2(Double(data[8]) / 16)).rounded())
    }
}

extension Synth {
    func vlParameter(_ address: Int, _ value: Int) {
        var system = channels[0].vlControls.system
        guard system.set(address, value), system != channels[0].vlControls.system else { return }
        for i in 0..<16 { channels[i].vlControls.system = system }
        if address == 0x0d || address == 0x0e { return }
        // Include held VL voices after a program change. Never disturb
        // the modulation ticks of ordinary voices sharing the part.
        let slots = voices.slots
        for i in voices.indices where slots[i].region != nil && slots[i].vl && slots[i].channel < 16 {
            let channel = channels[slots[i].channel]
            if address == 0x0f || channel.vlControls.uses(2) {
                slots[i].update(channel, rate, initial: false)
            }
        }
    }
}
