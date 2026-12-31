// SPDX-License-Identifier: MIT

// MIDI addresses only. The two XGlite voice lists overlap, but their kits
// are not a superset. Bit n is zero-based PC n. See Docs/MIDI.md.
enum XGLite {
    static func programs(_ profile: Int, _ lsb: Int) -> UInt128 {
        // A few basic voices are listed on the panel pages instead. Always
        // keep all 128 GM capital tones available at MSB 0, LSB 0.
        if lsb == 0 { return .max }
        let voices = common(lsb)
        return profile == Profile.liteExtended ? voices | additional(lsb) : voices
    }

    static func accepts(_ profile: Int, _ kind: Int, _ program: Int) -> Bool {
        let extended = profile == Profile.liteExtended
        let mask: UInt128 = switch kind {
        case Kind.drum: extended ? 0x4001000000800001_0c01010103010103 : 0x0001000000800000_0001010103010103
        case Kind.sfxKit: extended ? 0x1004000000000000_01c8019000300003 : 0x8005000000000000_01c0019000000003
        default: 0x000f001f07ff007f_0087003f0001000b
        }
        return mask & (1 << program) != 0
    }

    static func controller(_ cc: Int) -> Bool {
        switch cc {
        case 0, 1, 5, 6, 7, 10, 11, 32, 38, 64, 65, 71...74, 82...84, 91, 93, 96, 97, 100, 101, 120, 121, 123...127: true
        default: false
        }
    }

    // Include panel entries at standard XG addresses, e.g. Taisho-kin
    // (LSB 96, PC 107). Ignore panel-only banks and layered presets.
    private static func common(_ lsb: Int) -> UInt128 {
        switch lsb {
        case 1: 0x0000000000000000_00000000000018ff
        case 3: 0x0000000000000000_0013000000000000
        case 6: 0x0000000000030000_1000008000000000
        case 8: 0x0000000000030000_0003110000000000
        case 12: 0x0000000400000000_0000008000000000
        case 14: 0x0000000400000000_0000000000000000
        case 16: 0x0000000000800000_0000000000000000
        case 18: 0x0000000c00030000_8200008200000000
        case 19: 0x0000000800030000_0000008000000000
        case 20: 0x0000000000020000_4000000000000000
        case 24: 0x0000000000020000_0000000000020000
        case 25: 0x0000000000000000_0000000001000000
        case 27: 0x0000000200000000_0000000000000000
        case 28: 0x0000020000000000_0000000400000000
        case 32: 0x0000010000000000_111000180c4b0034
        case 33: 0x0000000000000000_0000000800030000
        case 34: 0x0000000000000000_0000000800010000
        case 35: 0x0000010400400000_2081000002098040
        case 37: 0x0000000000000000_1000000000030000
        case 40: 0x0000000c00000006_005350c352190001
        case 41: 0x0000000400000000_8043008052000021
        case 42: 0x0000000400000000_0001000000000000
        case 43: 0x0000000000000000_0000002221000000
        case 45: 0x0000000000000000_0001000310000000
        case 64: 0x0060002901910000_00c40000008d1400
        case 65: 0x0060006d00850000_00000002800d0000
        case 66: 0x0020000908010000_0000000080050000
        case 67: 0x0000002000000000_0000000000010000
        case 68: 0x0000002000000000_0000000000000000
        case 70: 0x0000002400000000_0000000000000000
        case 71: 0x0000002400000000_0000000000000000
        case 72: 0x0000000400000000_0000000000000000
        case 96: 0x00198a2000020000_000000000300c000
        case 97: 0x00050b0000000000_0000000000005000
        case 98: 0x0005020000000000_0000000000001000
        case 99: 0x0001000000000000_0000000000000000
        case 100: 0x0001000000000000_0000000000000000
        default: 0
        }
    }

    private static func additional(_ lsb: Int) -> UInt128 {
        switch lsb {
        case 8: 0x0000004000000000_0000000000000000
        case 12: 0x0000000000000000_4000000000000000
        case 14: 0x0000004000000000_0000000000000000
        case 16: 0x0000000002000000_0510000003000000
        case 17: 0x0000000002000000_0100000000000000
        case 18: 0x0000000002000000_0000004004000011
        case 20: 0x0000000080000000_0000004000000000
        case 24: 0x0000000000200000_4001004000000000
        case 25: 0x0000000000020000_0000000000000040
        case 27: 0x0000000080000000_4004001200000080
        case 32: 0x0000000000000000_4000008000200000
        case 33: 0x0000000000000000_0000000000000020
        case 34: 0x0000000000000000_0000000000000020
        case 35: 0x0000000000000000_0000004000000000
        case 36: 0x0000000000000000_0000000000010000
        case 38: 0x0000000000000000_0000000000010000
        case 40: 0x0000000000020000_a000000000000034
        case 41: 0x0000000000020004_2000000000000004
        case 42: 0x0000000000000000_2000000000000020
        case 43: 0x0000000000000002_0000000010000000
        case 45: 0x0000000100020000_c000000000000830
        case 64: 0x000080d6be280004_c00200c000000090
        case 65: 0x0000000036100000_0006004000000080
        case 66: 0x0000006484000000_0000004000000000
        case 67: 0x0000004c0c000000_0000000000000000
        case 68: 0x0000004400000000_0000000000000000
        case 69: 0x0000004400000000_0000000000000000
        case 96: 0x0000011000000000_0000004800000000
        case 97: 0x0000800000000000_0000000800008000
        case 101: 0x0001000000000000_0000000000000000
        default: 0
        }
    }
}

extension EffectSettings {
    // Nearest supported LSB in the PSR-E373 effect map, ties toward the
    // lower number. Approximate the listed programs with our stereo room
    // and modulated delay. Unassigned MSBs select No Effect.
    mutating func liteEffect(_ address: Int, _ msb: Int, _ lsb: Int) {
        if address == 0 {
            reverbType = (1...4).contains(msb) ? msb : 0
            feedback = switch msb {
            case 1: lsb == 0 ? 1 : lsb <= 8 ? 1.12 : lsb <= 16 ? 1.04 : lsb <= 20 ? 1.08 : 1.18
            case 2: lsb <= 3 ? 0.72 : lsb <= 12 ? 0.83 : lsb <= 18 ? 0.68 : 0.78
            case 3: lsb <= 8 ? 0.82 : lsb <= 16 ? 0.86 : 0.91
            case 4: lsb <= 8 ? 0.94 : lsb <= 16 ? 0.98 : 1.03
            default: 1
            }
        } else {
            chorusType = (65...67).contains(msb) ? msb : 0
            let shape: SIMD4<Float> = switch msb {
            case 65 where lsb >= 2: .init(0.38, 0.004, 0.019, 0.12)
            case 66 where lsb <= 8: .init(0.25, 0.003, 0.012, 0.07)
            case 66: .init(0.44, 0.002, 0.014, 0.08)
            case 67 where lsb <= 4: .init(0.53, 0.001, 0.002, 0.60)
            case 67 where lsb <= 12: .init(0.34, 0.002, 0.003, 0.68)
            case 67: .init(0.77, 0.0015, 0.002, -0.55)
            default: .init(0.65, 0.003, 0.016, 0)
            }
            chorusRate = shape.x
            chorusDepth = shape.y
            chorusDelay = shape.z
            chorusFeedback = shape.w
        }
    }
}
