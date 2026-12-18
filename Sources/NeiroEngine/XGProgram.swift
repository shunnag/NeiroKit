// SPDX-License-Identifier: MIT

// MU100 Sound List, pp. 15–21 and 40–44. Store device values, never
// sample-rate-dependent coefficients, in a snapshot. The same types occur
// in Variation and in both dedicated insertion blocks. Insertion P1...P10
// have separate, mutually exclusive addresses for 7- and 14-bit effects.
struct XGProgram: Equatable {
    var msb = 0, lsb = 0, part = 127
    var controls = SIMD8<UInt8>(repeating: 64)
    var values = SIMD16<UInt16>()

    static var initialInsert: Self {
        var s = Self()
        s.select(0x49, 0)
        return s
    }

    var delay: Bool { (5...8).contains(msb) && lsb == 0 }
    var active: Bool {
        switch (msb, lsb) {
        case (0x50, 0...1): true
        case (0x41...0x42, 0...2), (0x41...0x43, 8), (0x43, 0...1), (0x44, 0), (0x57...0x58, 0): true
        case (5...8, 0), (0x45...0x4e, 0), (0x48, 8), (0x49, 1), (0x51, 0), (0x53...0x55, 0): true
        default: false
        }
    }
    var dedicated: Bool {
        if (0x41...0x43).contains(msb) { return active }
        return active && msb != 0x50 && msb != 0x55 && msb != 0x58 && lsb == 0
    }

    subscript(_ id: Int) -> Int { Int(values[id - 1]) }

    mutating func select(_ high: Int, _ low: Int) {
        msb = high
        lsb = low
        values = .zero
        if !active { return }
        // The initial distortion block is specified in table 1-6. Neutral
        // EQ gains and amp voicing are NeiroKit starting points.
        switch high {
        case 5: values = SIMD16(2500, 3750, 3400, 3750, 81, 127, 10, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 6: values = SIMD16(2500, 3750, 3400, 3750, 81, 10, 0, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 7: values = SIMD16(2500, 81, 3300, 81, 10, 1250, 1650, 64, 0, 64, 0, 0, 28, 64, 46, 64)
        case 8: values = SIMD16(2500, 3300, 81, 2, 10, 0, 0, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 0x41, 0x42:
            let tone = low == 8 ? 3 : low
            let speeds = high == 0x41 ? SIMD4<UInt16>(6, 12, 26, 9) : SIMD4<UInt16>(10, 17, 30, 6)
            let widths = SIMD4<UInt16>(54, 78, 46, 94)
            let delays = SIMD4<UInt16>(106, 96, 112, 99)
            values = SIMD16(speeds[tone], widths[tone], high == 0x41 ? 77 : 64, delays[tone],
                            0, 28, 64, 46, 64, 64, 46, 64, 10, 0, 0, 0)
        case 0x43:
            values = SIMD16(low == 0 ? 6 : 15, 72, low == 1 ? 22 : 105, low == 8 ? 8 : 22,
                            0, 28, 64, 46, 64, 64, 46, 64, 10, 124, 0, 0)
        case 0x44: values = SIMD16(12, 70, 106, 0, 0, 28, 64, 46, 64, 64, 46, 64, 10, 0, 0, 0)
        case 0x57: values = SIMD16(72, 30, 40, 0, 0, 0, 0, 0, 0, 64, 28, 64, 46, 64, 0, 0)
        case 0x58: values = SIMD16(106, 1, 0, 0, 0, 28, 64, 46, 64, 64, 0, 0, 0, 0, 0, 0)
        case 0x45: values = SIMD16(76, 84, 0, 0, 0, 20, 64, 46, 64, 127, 34, 64, 10, 0, 0, 0)
        case 0x46: values = SIMD16(80, 84, 0, 0, 0, 20, 64, 46, 64, 0, 34, 64, 10, 64, 0, 0)
        case 0x47: values = SIMD16(20, 100, 0, 0, 0, 20, 64, 46, 64, 0, 34, 64, 10, 0, 0, 0)
        case 0x48: values = SIMD16(10, 80, 56, 92, 0, 20, 64, 46, 64, 64, 6, 0, low == 8 ? 100 : 0, 0, 0, 0)
        case 0x4e: values = SIMD16(28, 76, 54, 30, 0, 20, 64, 46, 64, 127, 0, 0, 0, 0, 0, 0)
        case 0x49, 0x4a:
            values = SIMD16(40, 20, 72, 53, 64, 0, 43, 74, 10, 127, high == 0x49 ? 120 : 16, 0, 0, 0, 0, 0)
            if low == 1 { values[11] = 4; values[12] = 9; values[13] = 109; values[14] = 3 }
        case 0x4b:
            values = SIMD16(40, 1, 53, 64, 0, 0, 0, 0, 0, 127, 64, 0, 0, 0, 0, 0)
        case 0x4c:
            values = SIMD16(64, 34, 64, 10, 64, 20, 46, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x4d:
            values = SIMD16(20, 64, 46, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x50: values = SIMD16(64, 0, 71, 57, 64, 0, 0, 0, 0, 64, 1, 100, 127, 100, 0, 0)
        case 0x51: values = SIMD16(44, 44, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x53: values = SIMD16(4, 9, 109, 3, 80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x54: values = SIMD16(0, 9, 67, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x55: values = SIMD16(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 13, 13, 0, 0, 0, 0)
        default: break
        }
    }

    func accepts(_ id: Int, _ value: Int) -> Bool {
        guard active, value >= 0, (1...16).contains(id) else { return false }
        if msb == 0x49 && lsb == 1 && (12...15).contains(id) {
            return XGProgram.compressor(id - 11, value)
        }
        switch (msb, id) {
        case (0x41...0x44, 1...2), (0x41...0x43, 4), (0x44, 3),
             (0x57, 2...3), (0x58, 1): return value <= 127
        case (0x41...0x43, 3), (0x41...0x44, 10), (0x57...0x58, 10): return (1...127).contains(value)
        case (0x41...0x42, 15), (0x58, 2): return value <= 1
        case (0x43, 14): return (4...124).contains(value)
        case (0x57, 1): return (14...114).contains(value)
        case (0x45...0x48, 1...2), (0x46...0x48, 3), (0x4e, 1...3), (0x4e, 11): return value <= 127
        case (0x41...0x48, 6), (0x4e, 6), (0x57, 11), (0x58, 6): return (4...40).contains(value)
        case (0x41...0x48, 7), (0x41...0x48, 9), (0x41...0x47, 12),
             (0x57, 12), (0x57, 14), (0x58, 7), (0x58, 9),
             (0x4e, 7), (0x4e, 9): return (52...76).contains(value)
        case (0x41...0x48, 8), (0x4e, 8), (0x57, 13), (0x58, 8): return (28...58).contains(value)
        case (0x45, 10), (0x48, 4), (0x48, 10), (0x4e, 10): return (1...127).contains(value)
        case (0x41...0x47, 11): return (14...54).contains(value)
        case (0x41...0x47, 13), (0x4e, 4): return (10...120).contains(value)
        case (0x46, 14): return (4...124).contains(value)
        case (0x46, 15): return value <= 1
        case (0x47, 4): return value <= 5
        case (0x48, 11): return (lsb == 0 ? 4...12 : 3...6).contains(value)
        case (0x48, 12): return lsb == 0 && value <= 1
        case (0x48, 13): return lsb == 8 && (4...124).contains(value)
        case (0x50, 1): return (40...88).contains(value)
        case (0x50, 2), (0x50, 12), (0x50, 14): return value <= 127
        case (0x50, 3...4): return (14...114).contains(value)
        case (0x50, 5), (0x50, 10...11), (0x50, 13): return (1...127).contains(value)
        case (0x51, 1): return (28...58).contains(value)
        case (0x51, 2...3), (0x54, 4): return value <= 127
        case (0x53, 1...5), (0x54, 1...2): return XGProgram.compressor(id, value)
        case (0x54, 3): return (55...97).contains(value)
        case (0x55, 11...12): return value <= 26
        case (5...6, 1...4): return (1...7429).contains(value)
        case (7, 1), (7, 3), (7, 6...7), (8, 1...2): return (1...3714).contains(value)
        case (5...6, 5), (7, 2), (7, 4), (8, 3), (5...8, 10): return (1...127).contains(value)
        case (5, 7), (6, 6), (7...8, 5): return (1...10).contains(value)
        case (5, 6), (7, 8): return value <= 127
        case (8, 4): return value <= 2
        case (5...8, 13): return (4...40).contains(value)
        case (5...8, 14), (5...8, 16): return (52...76).contains(value)
        case (5...8, 15): return (28...58).contains(value)
        case (0x49...0x4a, 1), (0x49...0x4a, 5), (0x4b, 1), (0x4b, 4),
             (0x49...0x4b, 11): return value <= 127
        case (0x49...0x4a, 2), (0x4d, 1): return (4...40).contains(value)
        case (0x49...0x4a, 3), (0x49...0x4a, 8), (0x4c, 1), (0x4c, 3),
             (0x4c, 5), (0x4d, 2), (0x4d, 4): return (52...76).contains(value)
        case (0x49...0x4a, 4), (0x4b, 3): return (34...60).contains(value)
        case (0x49...0x4a, 7), (0x4c, 2): return (14...54).contains(value)
        case (0x49...0x4a, 9), (0x4c, 4): return (10...120).contains(value)
        case (0x49...0x4b, 10): return (1...127).contains(value)
        case (0x4b, 2): return value <= 3
        case (0x4c, 6): return (8...40).contains(value)
        case (0x4c, 7), (0x4d, 3): return (28...58).contains(value)
        case (0x4c, 15): return value <= 1
        default: return false
        }
    }

    private static func compressor(_ id: Int, _ value: Int) -> Bool {
        switch id {
        case 1: value <= 19
        case 2: value <= 15
        case 3: (79...121).contains(value)
        case 4: value <= 7
        default: value <= 127
        }
    }

    mutating func edit(_ id: Int, _ value: Int) {
        if accepts(id, value) { values[id - 1] = UInt16(value) }
    }

    var valid: Bool {
        if part >= 32 && part != 127 { return false }
        var defaults = Self()
        defaults.select(msb, lsb)
        for i in 1...16 where self[i] != defaults[i] && !accepts(i, self[i]) { return false }
        return true
    }
}

struct XGPrograms: Equatable {
    var first = XGProgram.initialInsert
    var second = XGProgram.initialInsert
    var variation = XGProgram()
}
