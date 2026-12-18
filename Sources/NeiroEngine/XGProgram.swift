// SPDX-License-Identifier: MIT

// MU100 Sound List, pp. 15–16 and 40–44. Store device values, never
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
    var active: Bool { delay || ((0x49...0x4d).contains(msb) && lsb == 0) }

    subscript(_ id: Int) -> Int { Int(values[id - 1]) }

    mutating func select(_ high: Int, _ low: Int) {
        msb = high
        lsb = low
        values = .zero
        if low != 0 { return }
        // The initial distortion block is specified in table 1-6. Neutral
        // EQ gains and amp voicing are NeiroKit starting points.
        switch high {
        case 5: values = SIMD16(2500, 3750, 3400, 3750, 81, 127, 10, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 6: values = SIMD16(2500, 3750, 3400, 3750, 81, 10, 0, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 7: values = SIMD16(2500, 81, 3300, 81, 10, 1250, 1650, 64, 0, 64, 0, 0, 28, 64, 46, 64)
        case 8: values = SIMD16(2500, 3300, 81, 2, 10, 0, 0, 0, 0, 64, 0, 0, 28, 64, 46, 64)
        case 0x49, 0x4a:
            values = SIMD16(40, 20, 72, 53, 64, 0, 43, 74, 10, 127, high == 0x49 ? 120 : 16, 0, 0, 0, 0, 0)
        case 0x4b:
            values = SIMD16(40, 1, 53, 64, 0, 0, 0, 0, 0, 127, 64, 0, 0, 0, 0, 0)
        case 0x4c:
            values = SIMD16(64, 34, 64, 10, 64, 20, 46, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x4d:
            values = SIMD16(20, 64, 46, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        default: break
        }
    }

    func accepts(_ id: Int, _ value: Int) -> Bool {
        guard lsb == 0, (1...16).contains(id) else { return false }
        switch (msb, id) {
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
