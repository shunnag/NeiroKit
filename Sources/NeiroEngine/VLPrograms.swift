// SPDX-License-Identifier: MIT

// Bank occupancy from the PLG100-VL voice lists, pp. 30–31. Each bit
// identifies one zero-based program in the corresponding MSB 81 bank.
// A hole in the table differs from a valid patch omitted by the SF2.
enum VLPrograms {
    static func present(_ variation: Int, _ program: Int) -> Bool {
        let bits: UInt128 = switch variation {
        case 112: 0xff04613f00bfffff_1f000fdf0d600000
        case 113: 0x0000210000bf1fff_1b000fde0c400000
        case 114: 0x00000000000f1797_0100050004400000
        case 115: 0x0000000000041217_0100010000000000
        case 116: 0x0000000000001006_0000010000000000
        case 117: 0x0000000000000006_0000000000000000
        case 118: 0x0000000000000004_0000000000000000
        case 119: 0x0000000000000004_0000000000000000
        default: 0
        }
        return bits & (1 << program) != 0
    }

    // Optional, approximate GM families selected for NeiroKit. The two
    // factory banks have independent numbering. Custom and Internal slots
    // are user-defined and cannot be inferred from the program number.
    static func substitute(_ r: Request) -> Int? {
        let pc = r.program
        if r.msb == 81 && present(112, pc) {
            // The extra synth and sound effects have different meanings in GM.
            return switch pc {
            case 96: 84
            case 97: 97
            case 98: 103
            case 99: 99
            case 100: 81
            case 101: 83
            case 120: 101
            case 121: 125
            case 122: 14
            case 123: 103
            case 124: 101
            case 125: 118
            case 126: 103
            case 127: 103
            default: pc
            }
        }
        guard r.msb == 33 else { return nil }
        return switch r.lsb {
        case 0: preset1(pc)
        case 1: preset2(pc)
        default: nil
        }
    }

    private static func preset1(_ pc: Int) -> Int? {
        switch pc {
        case 0, 94, 107, 115: 84
        case 1, 11, 15, 16, 18, 20, 21, 23, 52, 56, 85, 89, 97, 101, 102, 106: 81
        case 2, 62, 67, 69: 103
        case 3: 30
        case 4: 97
        case 5, 14, 17, 25, 88, 93, 104, 116, 127: 82
        case 6, 41...43, 48, 50, 54: 38
        case 7, 44, 45, 47, 49, 53, 55: 39
        case 8: 37
        case 9, 34, 46: 36
        case 10: 18
        case 12, 13, 19, 22, 91, 95, 99, 100, 105: 80
        case 24, 96: 4
        case 26, 28, 29, 36...38: 33
        case 27, 39: 32
        case 30, 31, 35, 40: 34
        case 32, 33: 35
        case 51, 86, 87: 87
        case 57: 7
        case 58, 59: 104
        case 60: 114
        case 61: 45
        case 63: 14
        case 64: 118
        case 65: 125
        case 66, 68: 101
        case 70: 102
        case 71: 24
        case 72, 73, 79, 80, 125: 26
        case 74, 75, 78: 27
        case 76, 77: 28
        case 81: 29
        case 82...84: 83
        case 90, 98, 120: 62
        case 92: 86
        case 103: 99
        case 108, 109, 112, 122, 123: 71
        case 110: 109
        case 111, 114: 111
        case 113: 72
        case 117, 124: 68
        case 118: 65
        case 119: 69
        case 121: 66
        case 126: 77
        default: nil
        }
    }

    private static func preset2(_ pc: Int) -> Int? {
        switch pc {
        case 0, 9, 63, 110, 112: 82
        case 1, 113: 84
        case 2: 81
        case 3, 115: 111
        case 4, 16...22: 56
        case 5, 65...69: 64
        case 6, 70...77: 65
        case 7, 25: 57
        case 8, 50, 57, 58, 122: 76
        case 10, 78...86: 66
        case 11, 55, 56: 75
        case 12: 110
        case 13, 32...35, 116: 40
        case 14, 23, 24: 59
        case 15, 60, 111: 85
        case 26: 61
        case 27...30: 60
        case 31, 124: 58
        case 36, 37: 41
        case 38...40: 42
        case 41, 42: 43
        case 43...45: 72
        case 46...49, 51...53, 61, 127: 73
        case 54: 77
        case 59, 97: 70
        case 62, 117: 21
        case 64: 83
        case 87, 88: 67
        case 89...94, 125: 68
        case 95, 96: 69
        case 98...101, 126: 71
        case 102...104: 109
        case 105...107: 74
        case 108: 78
        case 109: 79
        case 114: 50
        case 118...121: 22
        case 123: 62
        default: nil
        }
    }
}
