// SPDX-License-Identifier: MIT

// MU100 Sound List, Multi Part 1D...28 and 4D...66. Six sources share
// the pitch, cutoff, amplitude, PMOD, FMOD and AMOD destinations. Pitch
// bend range is already shared with RPN 0, so it keeps a single owner.
struct XGControls {
    static let size = 38
    private(set) var data: SIMD64<UInt8> = .zero
    private(set) var changed = false

    init() {
        for i in 0..<6 {
            let offset = Self.base(i)
            data[offset] = 64
            data[offset + 1] = 64
            data[offset + 2] = 64
        }
        data[3] = 10
        data[24] = 16
        data[31] = 17
    }

    private static func base(_ i: Int) -> Int { i * 6 + (i < 4 ? 0 : i - 3) }

    static func index(_ address: Int) -> Int {
        address < 0x4d ? address - 0x1d : address - 0x4d + 12
    }

    static func valid(_ index: Int, _ value: Int) -> Bool {
        switch index {
        case 0, 6, 12, 18, 25, 32: (40...88).contains(value)
        case 24, 31: value <= 95
        default: value <= 127
        }
    }

    mutating func set(_ index: Int, _ value: Int) {
        if Self.valid(index, value) {
            data[index] = UInt8(value)
            changed = data != XGControls().data
        }
    }

    var ac1: Int { Int(data[24]) }
    var ac2: Int { Int(data[31]) }
    var defaultWheel: Bool { data[3] == 10 }

    // Keep independent SF2 routes. The unmodified wheel range is handled
    // by the existing 50-cent SF2 path. For explicit XG PMOD, one step
    // corresponds to about five cents. FMOD and AMOD are approximations.
    func apply(_ ch: Channel, _ key: Int, _ drum: Bool, _ g: inout Generators, vl: Bool = false) -> Float {
        let bend = vl ? ch.vlControls.system.bend(ch.bend) : ch.bend
        let levels = SIMD8<Float>(Float(ch.cc[1]) / 127, Float(bend - 8192) / 8192,
                                  Float(ch.aftertouch) / 127, Float(ch.pressure[key]) / 127,
                                  Float(ch.cc[ac1]) / 127, Float(ch.cc[ac2]) / 127, 0, 0)
        var amplitude: Float = 1
        for i in 0..<6 where levels[i] != 0 {
            let offset = Self.base(i), amount = levels[i]
            @inline(__always)
            func control(_ n: Int) -> Float { Float(Int(data[offset + n]) - 64) }
            if i != 1 { g[.fineTune] = g[.fineTune].plusProduct(100 * control(0), amount) }
            g[.filterCutoff] = g[.filterCutoff].plusProduct(150 * control(1), amount)
            let level = control(2)
            amplitude = amplitude.plusProduct(level / (level < 0 ? 64 : 63), amount)
            if i != 0 || !defaultWheel {
                g[.vibLFOPitch] = g[.vibLFOPitch].plusProduct(5 * Float(data[offset + 3]), amount)
            }
            if !drum {
                g[.modLFOFilter] = g[.modLFOFilter].plusProduct(75 * Float(data[offset + 4]), amount)
                g[.modLFOVolume] = g[.modLFOVolume].plusProduct(1.5 * Float(data[offset + 5]), amount)
            }
        }
        return amplitude.clamped(0, 2)
    }
}
