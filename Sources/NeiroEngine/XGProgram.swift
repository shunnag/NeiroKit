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
        s.values[4] = 64 // MU100 table 1-6, reset level of the dedicated block
        return s
    }

    var delay: Bool { (5...8).contains(msb) && lsb == 0 }
    var compound: Bool { (0x5f...0x61).contains(msb) && lsb <= 1 }
    var active: Bool {
        switch (msb, lsb) {
        case (1, 0...1), (2, 0...2), (3, 0...1), (4, 0), (9, 0...1), (10...11, 0),
             (0x10...0x13, 0), (0x14, 0...2): true
        case (0x56, 0), (0x5d...0x5e, 0), (0x5f...0x61, 0...1): true
        case (0x4e, 1...2), (0x50, 0...1), (0x52, 0...2), (0x52, 8): true
        case (0x41...0x42, 0...2), (0x41...0x43, 8), (0x43, 0...1), (0x44, 0), (0x57...0x58, 0): true
        case (5...8, 0), (0x45...0x4e, 0), (0x48, 8), (0x49, 1), (0x51, 0), (0x53...0x55, 0): true
        default: false
        }
    }
    var dedicated: Bool {
        if space { return (msb <= 4 || msb == 0x14) && active }
        if touch { return lsb == 0 || lsb == 8 }
        if msb == 0x56 || msb >= 0x5d { return false }
        if (0x41...0x43).contains(msb) { return active }
        return active && msb != 0x50 && msb != 0x55 && msb != 0x58 && lsb == 0
    }

    // The marked control parameter in the Yamaha parameter list is
    // adjusted from its stored value, never accumulated from the last
    // event. The range around the center is the signed depth in steps.
    func control(_ ch: UnsafePointer<Channel>) -> Int {
        if controls == SIMD8(repeating: 64) { return 0 }
        let cc = ch.pointee.cc
        var value = (Int(controls[0]) - 64) * cc[1]
        value += (Int(controls[2]) - 64) * ch.pointee.aftertouch
        value += (Int(controls[3]) - 64) * cc[ch.pointee.xgControls.ac1]
        value += (Int(controls[4]) - 64) * cc[ch.pointee.xgControls.ac2]
        let bend = (Int(controls[1]) - 64) * (ch.pointee.bend - 8192)
        return Int((Float(value) / 127 + Float(bend) / 8192).rounded())
    }

    subscript(_ id: Int) -> Int { Int(values[id - 1]) }

    // Slots 1 and 2 each have a smaller subtype map. Gray cells on
    // MU100 p. 10 resolve to column zero, including Variation-only
    // subtypes such as Phaser 2 or Auto Wah + Distortion.
    mutating func selectInsert(_ high: Int, _ low: Int) {
        select(high, low)
        if !dedicated && low != 0 { select(high, 0) }
        if !dedicated { select(0x40, 0) }
    }

    mutating func select(_ high: Int, _ low: Int) {
        msb = high
        lsb = low
        values = .zero
        if !active { return }
        if space { selectSpace(); return }
        // XG 1.26 pp. 27–28 and 1.35 p. 39. Use the device defaults when a file omits
        // individual parameters. Ignore reserved bytes in older profiles.
        switch high {
        case 5: values = SIMD16(3333, 1667, 5000, 5000, 74, 100, 10, 0, 0, 32, 0, 0, 28, 64, 46, 64)
        case 6: values = SIMD16(2500, 3750, 3752, 3750, 87, 10, 0, 0, 0, 32, 0, 0, 28, 64, 46, 64)
        case 7: values = SIMD16(1700, 80, 1780, 80, 10, 1700, 1780, 0, 0, 40, 0, 0, 28, 64, 46, 64)
        case 8: values = SIMD16(1700, 1750, 111, 1, 10, 0, 0, 0, 0, 32, 0, 0, 28, 64, 46, 64)
        case 0x41...0x43:
            let index = low == 8 ? 3 : low
            let motion: SIMD4<UInt16>
            switch (high, index) {
            case (0x41, 0): motion = .init(6, 54, 77, 106)
            case (0x41, 1): motion = .init(8, 63, 64, 30)
            case (0x41, 2): motion = .init(4, 44, 64, 110)
            case (0x41, _): motion = .init(9, 32, 69, 104)
            case (0x42, 0): motion = .init(12, 32, 64, 0)
            case (0x42, 1): motion = .init(28, 18, 90, 2)
            case (0x42, 2): motion = .init(4, 63, 44, 2)
            case (0x42, _): motion = .init(8, 29, 64, 0)
            case (0x43, 0): motion = .init(14, 14, 104, 2)
            case (0x43, 1): motion = .init(32, 17, 26, 2)
            default: motion = .init(4, 109, 109, 2)
            }
            let chorus = high == 0x41, celeste = high == 0x42, flange = high == 0x43
            let dark = index == 1 && !flange
            let highGain = chorus ? SIMD4<UInt16>(64, 58, 66, 64)
                : (celeste ? SIMD4<UInt16>(64, 60, 68, 66) : SIMD4<UInt16>(64, 60, 64, 64))
            let mix: UInt16 = chorus ? 64 : (celeste ? (dark ? 84 : 127) : (index == 3 ? 127 : 96))
            let hz: UInt16 = dark ? 42 : (celeste && index == 3 ? 51 : 46)
            values = SIMD16(motion.x, motion.y, motion.z, motion.w, 0, 28, dark ? 62 : 64, hz,
                            highGain[index], mix, chorus ? 46 : 40, celeste ? 68 : 64, 10,
                            flange ? 4 : 0, index == 3 && !flange ? 1 : 0, 0)
        case 0x44: values = SIMD16(12, 25, 16, 0, 0, 28, 64, 46, 64, 127, 46, 64, 10, 0, 0, 0)
        case 0x56: values = SIMD16(16, 26, 35, 70, 0, 24, 60, 45, 54, 127, 31, 45, 0, 0, 0, 0)
        case 0x57: values = SIMD16(54, 0, 0, 0, 0, 0, 0, 0, 0, 64, 28, 64, 46, 64, 0, 0)
        case 0x58: values = SIMD16(114, 0, 0, 0, 0, 28, 64, 46, 64, 64, 0, 0, 0, 0, 0, 0)
        case 0x45: values = SIMD16(81, 35, 0, 0, 0, 24, 60, 45, 54, 127, 33, 52, 30, 0, 0, 0)
        case 0x46: values = SIMD16(83, 56, 0, 0, 0, 28, 64, 46, 64, 0, 40, 64, 10, 64, 0, 0)
        case 0x47: values = SIMD16(76, 80, 32, 5, 0, 28, 64, 46, 64, 0, 40, 64, 10, 0, 0, 0)
        case 0x48: values = SIMD16(8, 111, 74, low == 8 ? 108 : 104, 0, 28, 64, 46, 64, 64,
                                   low == 8 ? 5 : 6, low == 0 ? 1 : 0, low == 8 ? 4 : 0, 0, 0, 0)
        case 0x4e, 0x52: selectWah()
        case 0x4a: values = SIMD16(29, 24, 68, 45, 55, 0, 41, 72, 10, 127, 104, 0, 0, 0, 0, 0)
        case 0x49:
            values = SIMD16(40, 20, 72, 53, 48, 0, 43, 74, 10, 127, 120, 0, 0, 0, 0, 0)
            if low == 1 { values[11] = 6; values[12] = 2; values[13] = 100; values[14] = 4 }
        case 0x4b:
            values = SIMD16(39, 1, 48, 55, 0, 0, 0, 0, 0, 127, 112, 0, 0, 0, 0, 0)
        case 0x4c:
            values = SIMD16(70, 34, 60, 10, 70, 28, 46, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x4d:
            values = SIMD16(28, 70, 46, 70, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x50:
            values = low == 0 ? SIMD16(64, 0, 74, 54, 64, 0, 0, 0, 0, 64, 1, 127, 127, 127, 0, 0)
                               : SIMD16(65, 50, 67, 61, 87, 0, 0, 0, 0, 32, 1, 127, 127, 127, 0, 0)
        case 0x51: values = SIMD16(44, 30, 48, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x53: values = SIMD16(6, 2, 100, 4, 96, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x54: values = SIMD16(0, 11, 82, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x5d: values = SIMD16(0, 15, 31, 63, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case 0x5e: values = SIMD16(2, 60, 6, 54, 5, 10, 1, 1, 0, 127, 0, 0, 0, 0, 1, 0)
        case 0x5f:
            values = low == 0 ? SIMD16(2500, 3000, 3750, 74, 70, 40, 48, 72, 74, 127, 0, 0, 0, 0, 0, 0)
                               : SIMD16(1900, 1400, 2500, 78, 60, 29, 55, 68, 72, 127, 0, 0, 0, 0, 0, 0)
        case 0x60:
            values = low == 0 ? SIMD16(3000, 72, 66, 40, 48, 72, 74, 0, 0, 127, 6, 2, 100, 4, 0, 0)
                               : SIMD16(3000, 72, 66, 29, 55, 68, 72, 0, 0, 127, 6, 2, 100, 4, 0, 0)
        case 0x61:
            values = low == 0 ? SIMD16(1600, 84, 64, 30, 48, 69, 72, 0, 0, 127, 40, 0, 30, 64, 0, 0)
                               : SIMD16(1600, 84, 64, 24, 55, 65, 70, 0, 0, 127, 40, 0, 30, 64, 0, 0)
        case 0x55: values = SIMD16(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 25, 0, 0, 0, 0)
        default: break
        }
    }

    func accepts(_ id: Int, _ value: Int) -> Bool {
        guard active, value >= 0, (1...16).contains(id) else { return false }
        if space { return acceptsSpace(id, value) }
        if msb == 0x4e || touch { return acceptsWah(id, value) }
        if msb == 0x49 && lsb == 1 && (12...15).contains(id) {
            return XGProgram.compressor(id - 11, value)
        }
        switch (msb, id) {
        case (0x41...0x44, 1...2), (0x41...0x43, 4), (0x44, 3),
             (0x57, 2...3), (0x58, 1): return value <= 127
        case (0x41...0x43, 3), (0x41...0x44, 10), (0x57...0x58, 10): return (1...127).contains(value)
        case (0x41...0x42, 15), (0x58, 2): return value <= 1
        case (0x43, 14): return (4...124).contains(value)
        case (0x56, 1...3): return value <= 127
        case (0x56, 4): return (1...127).contains(value)
        case (0x56, 11): return (14...54).contains(value)
        case (0x56, 12): return value <= 60
        case (0x57, 1): return (14...114).contains(value)
        case (0x45...0x48, 1...2), (0x46...0x48, 3): return value <= 127
        case (0x41...0x48, 6), (0x57, 11), (0x56, 6), (0x58, 6): return (4...40).contains(value)
        case (0x41...0x48, 7), (0x41...0x48, 9), (0x41...0x47, 12),
             (0x56, 7), (0x56, 9), (0x57, 12), (0x57, 14), (0x58, 7), (0x58, 9): return (52...76).contains(value)
        case (0x41...0x48, 8), (0x57, 13), (0x56, 8), (0x58, 8): return (28...58).contains(value)
        case (0x45, 10), (0x48, 4), (0x48, 10): return (1...127).contains(value)
        case (0x41...0x47, 11): return (14...54).contains(value)
        case (0x41...0x47, 13): return (10...120).contains(value)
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
        case (0x5d, 1): return value <= 4
        case (0x5d, 2): return (1...62).contains(value)
        case (0x5d, 3...4): return value <= 127
        case (0x5e, 1): return value <= 127
        case (0x5e, 2), (0x5e, 10): return (1...127).contains(value)
        case (0x5e, 3): return value <= 18
        case (0x5e, 4): return (10...60).contains(value)
        case (0x5e, 5): return value <= 5
        case (0x5e, 6): return (10...120).contains(value)
        case (0x5e, 7): return value <= 6
        case (0x5e, 8), (0x5e, 15): return value <= 1
        case (0x5f, 1...3), (0x60...0x61, 1): return (1...14860).contains(value)
        case (0x5f, 4), (0x60...0x61, 2), (0x5f...0x61, 10): return (1...127).contains(value)
        case (0x5f, 5...7), (0x60...0x61, 3...5), (0x61, 11...12): return value <= 127
        case (0x5f, 8...9), (0x60...0x61, 6...7): return (52...76).contains(value)
        case (0x60, 11...14): return XGProgram.compressor(id - 10, value)
        case (0x61, 13): return (10...120).contains(value)
        case (0x61, 14): return (52...67).contains(value)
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

    // MU100 Sound List, pp. 41–43. AD1 and AD2 are valid effect
    // destinations. They have no MIDI samples or input signal here.
    static func validPart(_ value: Int) -> Bool {
        value < 32 || value == 64 || value == 65 || value == 127
    }

    var valid: Bool {
        if !Self.validPart(part) { return false }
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
