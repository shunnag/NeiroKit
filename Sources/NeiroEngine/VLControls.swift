// SPDX-License-Identifier: MIT

// Yamaha PLG100-VL MIDI Data Format, pp. 37 and 41 (table 5). Each control is
// followed by a signed depth with 64 as neutral. These are independent
// of the two assignable controllers on an ordinary XG part.
struct VLControls: Equatable {
    static let count = 10
    var system = VLSystem()
    var sources = SIMD16<UInt8>()
    var depths = SIMD16<UInt8>(repeating: 64)
    // CC2, CC4 and CC13 reset to 127, 127 and 64 on the board. The
    // regular XG part and custom SF2 modulators still see their own
    // defaults. Only a received zero needs disambiguation in a snapshot.
    var zeroes: UInt8 = 0
    private(set) var changed = false
    var keyScaling = VLKeyScaling()

    static func flag(_ cc: Int) -> UInt8 {
        switch cc {
        case 2: 1
        case 4: 2
        case 13: 4
        default: 0
        }
    }

    mutating func receive(_ cc: Int, _ value: Int) {
        let bit = Self.flag(cc)
        if value == 0 { zeroes |= bit } else { zeroes &= ~bit }
    }

    mutating func refresh() {
        changed = sources != SIMD16<UInt8>() || depths != SIMD16<UInt8>(repeating: 64)
    }

    mutating func set(_ address: Int, _ value: Int) -> Bool {
        guard (3...0x16).contains(address) else { return false }
        let i = (address - 3) / 2
        if address & 1 == 1 {
            guard value <= 98 else { return false }
            sources[i] = UInt8(value)
        } else {
            depths[i] = UInt8(value)
        }
        refresh()
        return true
    }

    func uses(_ cc: Int) -> Bool {
        if !changed || cc == 0 || cc == 32 || cc > 95 { return false }
        for i in 0..<Self.count where sources[i] == cc { return true }
        return false
    }

    private func source(_ code: Int, _ ch: Channel, _ velocity: Float, _ attack: Bool) -> Float {
        switch code {
        case 2: return system.breath(ch, velocity, attack)
        case 96: return Float(ch.aftertouch) / 127
        case 97: return velocity
        case 98: return Float(system.bend(ch.bend)) / 16_383
        default:
            let n = ch.cc[code]
            if n == 0 && (Self.flag(code) & ~zeroes) != 0 { return code == 13 ? 64 / 127 : 1 }
            return Float(n) / 127
        }
    }

    var breathOnly: Bool {
        var pressure = SIMD16<UInt8>(repeating: 64)
        pressure[0] = 127
        return depths == pressure && sources[0] == 2
    }

    // A positive pressure depth rises with the source. The same sign
    // reduces tonguing, damping and absorption. Negative depth reverses
    // each response. Off keeps full pressure and a centered embouchure.
    func values(_ ch: Channel, _ velocity: Float, attack: Bool = false) -> SIMD16<Float> {
        var out = SIMD16<Float>()
        for i in 0..<Self.count {
            let d = Int(depths[i]) - 64
            if d == 0 { continue }
            let depth = Float(abs(d)) / (d < 0 ? 64 : 63)
            let code = Int(sources[i])
            if code == 0 || code == 32 {
                // An unassigned effects control can still have a fixed
                // amount, set by its negative depth.
                if (3...6).contains(i) && d < 0 { out[i] = depth }
                continue
            }
            let x = source(code, ch, velocity, attack)
            switch i {
            case 0, 2, 8, 9:
                // Store pressure loss so all neutral values are zero.
                out[i] = depth * (d < 0 ? x : 1 - x)
            case 1:
                let center: Float = code == 98 ? 8192 / 16_383 : 64 / 127
                let offset = (x - center) / (x < center ? center : 1 - center)
                out[i] = (d < 0 ? -depth : depth) * offset
            default:
                out[i] = depth * (d < 0 ? 1 - x : x)
            }
        }
        return out
    }
}
