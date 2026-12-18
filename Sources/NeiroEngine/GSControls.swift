// SPDX-License-Identifier: MIT

// SC-88Pro MIDI implementation, pp. 199–201. Six sources, eleven
// destinations each. RPN 0 already owns the bend range at 40 2x 10.
// Store the other 65 depths at fixed offsets, without per-note allocation.
struct GSControls {
    static let bendRange = 11
    static let size = 2 + 65
    private var data = SIMD64<UInt8>()
    private var last: UInt8 = 0
    private(set) var firstCC = 16, secondCC = 17
    private(set) var changed = false

    init() {
        for source in 0..<6 {
            let base = source * 11
            for column in 0...3 where base + column != Self.bendRange {
                self[base + column] = 64
            }
            self[base + 7] = 64
        }
        self[4] = 10
    }

    subscript(_ index: Int) -> Int {
        get {
            let slot = index < Self.bendRange ? index : index - 1
            return Int(slot < 64 ? data[slot] : last)
        }
        set {
            let slot = index < Self.bendRange ? index : index - 1
            if slot < 64 { data[slot] = UInt8(newValue) }
            else { last = UInt8(newValue) }
        }
    }

    static func valid(_ index: Int, _ value: Int) -> Bool {
        index % 11 == 0 ? (index == bendRange ? 64...88 : 40...88).contains(value) : (0...127).contains(value)
    }

    mutating func assign(_ first: Bool, _ controller: Int) {
        if first { firstCC = controller } else { secondCC = controller }
        refresh()
    }

    mutating func refresh() {
        changed = firstCC != 16 || secondCC != 17 || last != 0 || data != GSControls().data
    }

    // The chart gives 0, 10 cents at 0A, and 600 cents at 7F.
    // Approximate intermediate depths with a continuous slope at 0A.
    private static func pitchDepth(_ raw: Int) -> Float {
        let t = Float(max(0, raw - 10)) / 117
        return Float(raw).plusProduct(473, t * t)
    }

    // LFO 1 shares the SoundFont vibrato oscillator. LFO 2 shares
    // the modulation oscillator. Custom SF2 routes remain independent.
    func apply(_ ch: borrowing Channel, _ key: Int, _ g: inout Generators) -> GSModulation {
        let bend = ch.bend - 8192
        let levels = SIMD8<Float>(Float(ch.cc[1]) / 127, Float(bend) / (bend < 0 ? 8192 : 8191),
                                  Float(ch.aftertouch) / 127, Float(ch.pressure[key]) / 127,
                                  Float(ch.cc[firstCC]) / 127, Float(ch.cc[secondCC]) / 127, 0, 0)
        var result = GSModulation()
        for i in 0..<6 where levels[i] != 0 {
            let base = i * 11, amount = levels[i]
            @inline(__always)
            func bipolar(_ column: Int) -> Float {
                let delta = self[base + column] - 64
                return Float(delta) / (delta < 0 ? 64 : 63)
            }
            if i != 1 {
                g[.fineTune] = g[.fineTune].plusProduct(100 * Float(self[base] - 64), amount)
            }
            g[.filterCutoff] = g[.filterCutoff].plusProduct(9600 * bipolar(1), amount)
            result.gain = result.gain.plusProduct(bipolar(2), amount)
            result.rate1 = result.rate1.plusProduct(10 * bipolar(3), amount)
            // The default wheel route is applied in SF2 source order.
            if i != 0 || self[4] != 10 {
                g[.vibLFOPitch] = g[.vibLFOPitch].plusProduct(Self.pitchDepth(self[base + 4]), amount)
            }
            result.wave.cutoff = result.wave.cutoff.plusProduct(Float(self[base + 5]) * (2400 / 127), amount)
            result.wave.level1 = result.wave.level1.plusProduct(Float(self[base + 6]) / 127, amount)
            result.rate2 = result.rate2.plusProduct(10 * bipolar(7), amount)
            g[.modLFOPitch] = g[.modLFOPitch].plusProduct(Self.pitchDepth(self[base + 8]), amount)
            g[.modLFOFilter] = g[.modLFOFilter].plusProduct(Float(self[base + 9]) * (2400 / 127), amount)
            result.wave.level2 = result.wave.level2.plusProduct(Float(self[base + 10]) / 127, amount)
        }
        result.gain = result.gain.clamped(0, 2)
        result.wave.level1 = result.wave.level1.clamped(-1, 1)
        result.wave.level2 = result.wave.level2.clamped(-1, 1)
        return result
    }
}

struct GSModulation {
    var gain: Float = 1
    var rate1: Float = 0, rate2: Float = 0
    var wave = GSWave()
}

struct GSWave {
    var cutoff: Float = 0, level1: Float = 0, level2: Float = 0

    var active: Bool { cutoff != 0 || level1 != 0 || level2 != 0 }

    func tremolo(_ first: Float, _ second: Float) -> Float {
        // Keep the instantaneous level between silence and the dry gain.
        let a = 1 + 0.5 * (level1 * first - abs(level1))
        let b = 1 + 0.5 * (level2 * second - abs(level2))
        return a * b
    }
}

extension Synth {
    // Roland's SoundCanvas live layer example combines three adjacent
    // wheel controls on an SC-55. Never cross a row's unused addresses.
    func gsControl(_ part: Int, _ address: Int, _ data: Payload) {
        let row = address >> 4, column = address & 15
        guard row < 6, column + data.count <= 11 else { return }
        let start = row * 11 + column
        for i in 0..<data.count where !GSControls.valid(start + i, data[i]) { return }
        for i in 0..<data.count {
            let index = start + i
            if index == GSControls.bendRange {
                channels[part].bendSemitones = data[i] - 64
                channels[part].bendCents = 0
            } else {
                channels[part].gsControls[index] = data[i]
            }
        }
        channels[part].gsControls.refresh()
        update(part)
    }
}
