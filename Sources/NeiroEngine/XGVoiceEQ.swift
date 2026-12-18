// SPDX-License-Identifier: MIT
import Darwin

// One signal per SF2 layer, before panning, inserts and effect sends.
// Keep coefficients per XG part or drum key and history per active voice.
struct MonoSection {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    @inline(__always)
    func step(_ x: Double, _ z: inout SIMD2<Double>) -> Double {
        let y = z.x.plusProduct(x, b0)
        z.x = z.y.plusProduct(x, b1).plusProduct(y, a1)
        z.y = (x * b2).plusProduct(y, a2)
        return y
    }
}

// MU100 tables 1-8 and 1-11. Store MIDI values, never sample-rate
// dependent coefficients. The last byte is the separate HPF block.
struct XGVoiceEQ: Equatable {
    static let fields = 5
    static let parts = 32, total = 32 + 4 * 128
    var low: UInt8 = 64, high: UInt8 = 64, bass: UInt8 = 12, treble: UInt8 = 54, hpf: UInt8 = 64

    static func drum(_ setup: Int, _ key: Int) -> Int { parts + setup * 128 + key }

    static func drumField(_ address: Int) -> Int {
        switch address {
        case 0x20, 0x21: address - 0x20
        case 0x24, 0x25: address - 0x22
        case 0x50: 4
        default: -1
        }
    }

    static func nrpnField(_ parameter: Int) -> Int {
        switch parameter {
        case 48, 49: parameter - 48
        case 52, 53: parameter - 50
        case 36: 4
        default: -1
        }
    }

    static func valid(_ i: Int, _ value: Int) -> Bool {
        switch i {
        case 0, 1, 4: (0...127).contains(value)
        case 2: (4...40).contains(value)
        case 3: (28...58).contains(value)
        default: false
        }
    }

    mutating func set(_ i: Int, _ value: Int) {
        guard Self.valid(i, value) else { return }
        switch i {
        case 0: low = UInt8(value)
        case 1: high = UInt8(value)
        case 2: bass = UInt8(value)
        case 3: treble = UInt8(value)
        default: hpf = UInt8(value)
        }
    }
}

private struct ToneSections {
    var hp = MonoSection(), low = MonoSection(), high = MonoSection()
    var mask: UInt8 = 0
    var revision: UInt64 = 0

    init() {}

    init(_ image: XGVoiceEQ, _ corners: FilterCorners, _ revision: UInt64) {
        self.revision = revision
        // SF2 does not supply a base high-pass cutoff. Keep the dry
        // signal at and below center. Sweep up the XG frequency table.
        if image.hpf > 64 {
            let code = (Int(image.hpf) - 65) * 60 / 62
            hp = StereoSection(.highPass, corner: corners[code]).mono
            mask |= 1
        }
        func gain(_ value: UInt8) -> Double {
            Double(Int(value) - 64) * (value < 64 ? 12.0 / 64 : 12.0 / 63)
        }
        if image.low != 64 {
            low = StereoSection(.lowShelf, corner: corners[Int(image.bass)], decibels: gain(image.low)).mono
            mask |= 2
        }
        if image.high != 64 {
            high = StereoSection(.highShelf, corner: corners[Int(image.treble)], decibels: gain(image.high)).mono
            mask |= 4
        }
    }
}

private struct ToneHistory {
    var revision: UInt64 = 0
    var hp = SIMD2<Double>.zero, low = SIMD2<Double>.zero, high = SIMD2<Double>.zero
}

struct XGVoiceFilters {
    private let corners: FilterCorners
    let settings: UnsafeMutablePointer<XGVoiceEQ>
    private let sections: UnsafeMutablePointer<ToneSections>
    private let states: UnsafeMutableBufferPointer<ToneHistory>
    private var revision: UInt64 = 0
    private var active = 0
    // One group of 32 for parts, four groups per drum setup. Clearing
    // a kit need only rebuild sections that received explicit edits.
    private var groups: UInt32 = 0
    private var edited = SIMD32<UInt32>()

    init(_ corners: FilterCorners, _ voices: Int, _ storage: Storage) throws {
        self.corners = corners
        settings = try storage.buffer(repeating: XGVoiceEQ(), count: XGVoiceEQ.total).baseAddress!
        sections = try storage.buffer(repeating: ToneSections(), count: XGVoiceEQ.total).baseAddress!
        states = try storage.buffer(repeating: ToneHistory(), count: voices)
    }

    var enabled: Bool { active != 0 }

    func clear() {
        if enabled { states.update(repeating: ToneHistory()) }
    }

    mutating func reset(_ setup: Int? = nil) {
        if groups == 0 { return }
        var pending = groups
        if let setup { pending &= 15 << (XGVoiceEQ.drum(setup, 0) >> 5) }
        while pending != 0 {
            let group = pending.trailingZeroBitCount
            var bits = edited[group]
            while bits != 0 {
                replace(group * 32 + bits.trailingZeroBitCount, XGVoiceEQ())
                bits &= bits &- 1
            }
            pending &= pending &- 1
        }
    }

    mutating func replace(_ i: Int, _ image: XGVoiceEQ) {
        guard image != settings[i] else { return }
        let group = i >> 5, mask: UInt32 = 1 << (i & 31)
        if image != XGVoiceEQ() {
            edited[group] |= mask
            groups |= 1 << group
        } else {
            edited[group] &= ~mask
            if edited[group] == 0 { groups &= ~(1 << group) }
        }
        if sections[i].mask != 0 { active -= 1 }
        settings[i] = image
        revision &+= 1
        sections[i] = ToneSections(image, corners, revision)
        if sections[i].mask != 0 { active += 1 }
    }

    mutating func set(_ i: Int, _ field: Int, _ value: Int) {
        var image = settings[i]
        image.set(field, value)
        replace(i, image)
    }

    func apply(_ voice: Int, _ address: Int, _ fresh: Bool,
               _ samples: UnsafeMutablePointer<Float>, _ n: Int) {
        guard address >= 0 else { return }
        let bands = sections + address
        let mask = bands.pointee.mask
        guard mask != 0 else { return }
        var z = states[voice]
        if fresh || z.revision != bands.pointee.revision {
            z = ToneHistory(revision: bands.pointee.revision)
        }
        for i in 0..<n {
            var x = Double(samples[i])
            if mask & 1 != 0 { x = bands.pointee.hp.step(x, &z.hp) }
            if mask & 2 != 0 { x = bands.pointee.low.step(x, &z.low) }
            if mask & 4 != 0 { x = bands.pointee.high.step(x, &z.high) }
            samples[i] = Float(x)
        }
        states[voice] = z
    }
}
