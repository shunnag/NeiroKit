// SPDX-License-Identifier: MIT
import Darwin
import simd

extension SIMD2 where Scalar == Double {
    @inline(__always)
    func plusProduct(_ a: Self, _ b: Self) -> Self {
        #if arch(arm64)
        simd.fma(a, b, self)
        #else
        self + a * b
        #endif
    }
}

// Bilinear transform of a prewarped analog section. The numerator and
// denominator are specified in descending powers of s. Stereo lanes share
// coefficients, never state. Double precision keeps narrow LF bands stable
// at high sample rates, including after the signal has died away.
struct StereoSection {
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1 = SIMD2<Double>.zero, z2 = SIMD2<Double>.zero

    enum Shape { case lowShelf, peak, highShelf, lowPass, highPass }

    init() {}

    init(_ shape: Shape, corner k: Double, gain: Int = 0, q: Double = 0.7071067811865476) {
        self.init(shape, corner: k, decibels: Double(gain), q: q)
    }

    init(_ shape: Shape, corner k: Double, decibels: Double, q: Double = 0.7071067811865476) {
        let square = k * k, width = k / q
        let a = exp2(decibels * (3.321928094887362 / 40))
        let slope = sqrt(a) * width
        switch shape {
        case .lowShelf:
            set(a, a * slope, a * a * square, a, slope, square)
        case .highShelf:
            set(a * a, a * slope, a * square, 1, slope, a * square)
        case .peak:
            set(1, a * width, square, 1, width / a, square)
        case .lowPass:
            set(0, 0, square, 1, width, square)
        case .highPass:
            set(1, 0, 0, 1, width, square)
        }
    }

    private mutating func set(_ p: Double, _ q: Double, _ r: Double,
                              _ u: Double, _ v: Double, _ w: Double) {
        let scale = 1 / (u + v + w)
        b0 = (p + q + r) * scale
        b1 = 2 * (r - p) * scale
        b2 = (p - q + r) * scale
        a1 = 2 * (u - w) * scale
        a2 = (v - u - w) * scale
    }

    var mono: MonoSection { MonoSection(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2) }

    mutating func clear() { z1 = .zero; z2 = .zero }

    // Check both delays in both channels. A zero crossing at the output
    // alone says nothing about the next sample. This threshold is many
    // orders below even the smallest subnormal Float32 sample.
    var drained: Bool {
        abs(z1.x) < 1e-80 && abs(z1.y) < 1e-80 && abs(z2.x) < 1e-80 && abs(z2.y) < 1e-80
    }

    @inline(__always)
    mutating func step(_ x: SIMD2<Double>) -> SIMD2<Double> {
        let y = z1.plusProduct(x, .init(repeating: b0))
        z1 = z2.plusProduct(x, .init(repeating: b1)).plusProduct(y, .init(repeating: a1))
        z2 = (x * b2).plusProduct(y, .init(repeating: a2))
        return y
    }
}

// Frequencies in Yamaha's XG parameter table 3, in hertz. End points are
// also used as bypass codes in some HPF and LPF messages.
func xgFrequency(_ code: Int) -> Double {
    let hz = SIMD64<UInt16>(
        20, 22, 25, 28, 32, 36, 40, 45, 50, 56, 63, 70, 80, 90, 100, 110,
        125, 140, 160, 180, 200, 225, 250, 280, 315, 355, 400, 450, 500, 560, 630, 700,
        800, 900, 1000, 1100, 1200, 1400, 1600, 1800, 2000, 2200, 2500, 2800, 3200, 3600, 4000, 4500,
        5000, 5600, 6300, 7000, 8000, 9000, 10000, 11000, 12000, 14000, 16000, 18000, 20000, 0, 0, 0)
    return Double(hz[code])
}

// Compute the prewarped corners once at instrument construction. The
// last two positions are reserved for the GS high shelf.
struct FilterCorners {
    private let values: UnsafeBufferPointer<Double>

    init(rate: Double, storage: Storage) throws {
        let data = try storage.buffer(repeating: 0.0, count: 63)
        for i in data.indices {
            let hz = i == 61 ? 3000.0 : (i == 62 ? 6000.0 : xgFrequency(i))
            data[i] = tan(Double.pi * min(0.475, hz / rate))
        }
        values = .init(data)
    }

    subscript(_ index: Int) -> Double { values[index] }
}

// Keep device values, independent of the host's sample rate. A module can
// have either GS part routing or the XG master equalizer at any one time.
struct EQSettings: Equatable {
    var parts = UInt32.max
    var gs = SIMD4<UInt8>(0, 64, 0, 64)
    var xg = SIMD32<UInt8>(0, 64, 12, 7, 0, 64, 28, 7, 0, 64, 34, 7, 0, 64, 46, 7,
                           0, 64, 52, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    var hasXG: Bool { xg != EQSettings().xg }
    var hasGS: Bool { gs != EQSettings().gs || parts != .max }

    static func validGS(_ address: Int, _ value: Int) -> Bool {
        switch address {
        case 0, 2: value <= 1
        case 1, 3: (52...76).contains(value)
        default: false
        }
    }

    static func validXG(_ address: Int, _ value: Int) -> Bool {
        switch address {
        case 0: value <= 4
        case 1, 5, 9, 13, 17: (52...76).contains(value)
        case 2: (4...40).contains(value)
        case 6, 10, 14: (14...54).contains(value)
        case 18: (28...58).contains(value)
        case 3, 7, 11, 15, 19: (1...120).contains(value)
        case 4, 20: value <= 1
        default: false
        }
    }

    mutating func preset(_ type: Int) {
        xg = EQSettings().xg
        // Frequencies from the MU80 owner's manual, pp. 96–97. The
        // non-flat gain contours are approximations, editable via SysEx.
        let frequency: SIMD8<UInt8>
        let gain: SIMD8<Int8>
        switch type {
        case 1:
            frequency = SIMD8(8, 16, 33, 44, 50, 0, 0, 0)
            gain = SIMD8(2, 1, -2, 1, 3, 0, 0, 0)
        case 2:
            frequency = SIMD8(16, 24, 34, 40, 48, 0, 0, 0)
            gain = SIMD8(-1, 0, 2, 1, -1, 0, 0, 0)
        case 3:
            frequency = SIMD8(16, 20, 36, 41, 50, 0, 0, 0)
            gain = SIMD8(4, 1, -2, 2, 4, 0, 0, 0)
        case 4:
            frequency = SIMD8(12, 24, 34, 50, 52, 0, 0, 0)
            gain = SIMD8(2, 0, -1, 0, 2, 0, 0, 0)
        default: return
        }
        xg[0] = UInt8(type)
        for i in 0..<5 {
            xg[4 * i + 1] = UInt8(64 + gain[i])
            xg[4 * i + 2] = frequency[i]
        }
    }
}

struct Equalizer {
    let rate: Double
    let corners: FilterCorners
    private let bands: UnsafeMutableBufferPointer<StereoSection>
    private var count = 0
    private var tail = 0
    private(set) var settings = EQSettings()
    private(set) var master = false

    init(rate: Double, storage: Storage) throws {
        self.rate = rate
        corners = try FilterCorners(rate: rate, storage: storage)
        bands = try storage.buffer(repeating: StereoSection(), count: 5)
    }

    var active: Bool { count > 0 }
    var parts: UInt32 { count > 0 && !master ? settings.parts : 0 }
    var hasTail: Bool { tail > 0 }

    mutating func clear() {
        for i in 0..<count { bands[i].clear() }
        tail = 0
    }

    mutating func setPart(_ i: Int, _ value: Int) {
        if value == 1 { settings.parts |= 1 << i }
        if value == 0 { settings.parts &= ~(1 << i) }
    }

    mutating func gsParameter(_ address: Int, _ value: Int) {
        if !EQSettings.validGS(address, value) { return }
        var next = settings
        next.gs[address] = UInt8(value)
        if next != settings { restore(next) }
    }

    mutating func xgParameter(_ address: Int, _ value: Int) {
        if !EQSettings.validXG(address, value) { return }
        var next = settings
        if address == 0 { next.preset(value) }
        else { next.xg[address] = UInt8(value) }
        if next != settings { restore(next) }
    }

    mutating func restore(_ image: EQSettings) {
        settings = image
        master = image.hasXG
        tail = 0
        count = 0
        if master {
            for i in 0..<5 {
                let base = i * 4, gain = Int(image.xg[base + 1]) - 64
                if gain == 0 { continue }
                let shape: StereoSection.Shape = image.xg[base + 4] == 1 ? .peak :
                    i == 0 ? .lowShelf : i == 4 ? .highShelf : .peak
                let corner = corners[Int(image.xg[base + 2])]
                let q = Double(image.xg[base + 3]) * 0.1
                bands[count] = StereoSection(shape, corner: corner, gain: gain, q: q)
                count += 1
            }
        } else {
            let low = Int(image.gs[1]) - 64, high = Int(image.gs[3]) - 64
            if low != 0 {
                bands[count] = StereoSection(.lowShelf, corner: corners[image.gs[0] == 0 ? 20 : 26], gain: low)
                count += 1
            }
            if high != 0 {
                bands[count] = StereoSection(.highShelf, corner: corners[image.gs[2] == 0 ? 61 : 62], gain: high)
                count += 1
            }
        }
    }

    private var drained: Bool {
        for j in 0..<count where !bands[j].drained { return false }
        return true
    }

    mutating func apply(_ mix: Mix, _ frames: Int) {
        // No extra frames of latency. A GS part contributes either to the
        // selected dry bus or to the unfiltered bus, never both. XG uses
        // the whole mix after the system effects.
        let l = master ? mix.left : mix.eqL, r = master ? mix.right : mix.eqR
        let lifetime = Int(rate * 6)
        for i in 0..<frames {
            var x = SIMD2(Double(l[i]), Double(r[i]))
            if x != .zero {
                tail = lifetime
            } else if tail == 0 {
                continue
            } else if tail & 127 == 0 && drained {
                // Periodic in sample time, independent of callback size.
                clear()
                continue
            }
            for j in 0..<count { x = bands[j].step(x) }
            if master {
                l[i] = Float(x.x)
                r[i] = Float(x.y)
            } else {
                mix.left[i] += Float(x.x)
                mix.right[i] += Float(x.y)
            }
            tail -= 1
            if tail == 0 { clear() }
        }
    }
}
