// SPDX-License-Identifier: MIT

// SC-88Pro, Effect list (printed pp.176–182) and DT1 at 40 03 xx.
// Store field bounds beside our initial patch so a controller, a direct
// edit and a restored snapshot use the same valid parameter domain.
struct GSProgram {
    private(set) var initial = SIMD32<UInt8>()
    private var minimum = SIMD32<UInt8>()
    private var maximum = SIMD32<UInt8>()
    private var feedbackFields: UInt32 = 0
    private(set) var first = 0, second = 0
    private(set) var mono = false
    private(set) var supported = true

    private mutating func set(_ address: Int, _ value: Int, _ high: Int = 127, low: Int = 0) {
        initial[address] = UInt8(value)
        minimum[address] = UInt8(low)
        maximum[address] = UInt8(high)
    }

    // The effect list quotes 0F...71, but the controller examples on
    // p.94 explicitly set 00 and 7F. Preserve the raw byte and saturate
    // at ±98% after applying the controller, not before.
    private mutating func feedback(_ address: Int, _ value: Int) {
        feedbackFields |= 1 << address
        set(address, value)
    }

    private mutating func gain(_ address: Int, _ decibels: Int = 0) {
        set(address, decibels + 64, 76, low: 52)
    }

    private mutating func tone(_ low: Int = 0, _ high: Int = 0) {
        gain(0x13, low)
        gain(0x14, high)
    }

    private mutating func pan(_ value: Int = 64) {
        set(0x15, value)
        mono = true
    }

    init(_ code: UInt16) {
        switch code {
        case 0: return
        case 0x0100: // Stereo EQ
            first = 0x16
            set(3, 0, 1)
            gain(4, 5)
            set(5, 0, 1)
            gain(6)
            set(7, 72)
            set(8, 1, 4)
            gain(9, 8)
            set(10, 56)
            set(11, 1, 4)
            gain(12, -8)
            set(0x16, 127)
        case 0x0101: // Spectrum
            first = 0x15
            second = 0x16
            let levels = SIMD8<Int8>(-4, 1, 3, 6, 2, -1, -4, -5)
            for i in 0..<8 { gain(i + 3, Int(levels[i])) }
            set(11, 1, 4)
            pan()
            set(0x16, 127)
        case 0x0102: // Enhancer
            first = 3
            second = 4
            set(3, 64)
            set(4, 64)
            tone(3)
            set(0x16, 127)
        case 0x0103: // Humanizer
            first = 5
            second = 0x16
            set(3, 48)
            set(4, 0, 1)
            set(5, 0, 4)
            set(6, 64)
            tone()
            pan()
            set(0x16, 127)
        case 0x0110, 0x0111: // Overdrive, Distortion
            let hard = code == 0x0111
            first = 3
            second = 0x15
            set(3, hard ? 76 : 48)
            set(4, hard ? 3 : 1, 3)
            set(5, 1, 1)
            tone(0, hard ? -8 : 0)
            pan()
            set(0x16, hard ? 84 : 96)
        case 0x0120: // Phaser
            first = 3
            second = 4
            phaser(3)
            tone()
            set(0x16, 104)
        case 0x0121: // Auto Wah
            first = 5
            second = 7
            set(3, 0, 1)
            set(4, 0)
            set(5, 68)
            set(6, 62)
            set(7, 40)
            set(8, 72)
            set(9, 1, 1)
            tone()
            pan()
            set(0x16, 96)
        case 0x0122: // Rotary
            first = 13
            second = 0x16
            set(3, 6)
            set(4, 113)
            set(5, 24)
            set(6, 127)
            set(7, 17)
            set(8, 120)
            set(9, 88)
            set(10, 64)
            set(11, 96)
            set(13, 0)
            tone()
            set(0x16, 127)
        case 0x0123: // Stereo Flanger
            first = 6
            second = 8
            set(3, 0, 2)
            set(4, 127)
            set(5, 16)
            set(6, 11)
            set(7, 24)
            feedback(8, 104)
            set(9, 90, 90)
            set(0x12, 64)
            tone()
            set(0x16, 104)
        case 0x0124: // Step Flanger
            first = 6
            second = 8
            set(3, 10)
            set(4, 5)
            set(5, 95)
            feedback(6, 79)
            set(7, 90, 90)
            set(8, 54)
            set(0x12, 64)
            tone()
            set(0x16, 96)
        case 0x0125, 0x0126: // Tremolo, Auto Pan
            first = 4
            second = 5
            set(3, 0, 4)
            set(4, 60)
            set(5, 96)
            tone()
            set(0x16, 127)
        case 0x0130, 0x0131: // Compressor, Limiter
            first = 0x15
            second = 0x16
            if code == 0x0130 {
                set(3, 72)
                set(4, 100)
                set(5, 0, 3)
            } else {
                set(3, 85)
                set(4, 3, 3)
                set(5, 16)
                set(6, 0, 3)
            }
            tone()
            pan()
            set(0x16, code == 0x0130 ? 104 : 127)
        case 0x0140: // Hexa Chorus
            first = 4
            second = 0x12
            set(3, 24)
            set(4, 8)
            set(5, 64)
            set(6, 5, 20)
            set(7, 66, 84, low: 44)
            set(8, 16, 20)
            set(0x12, 64)
            tone()
            set(0x16, 112)
        case 0x0141: // Tremolo Chorus
            first = 7
            second = 0x12
            set(3, 16)
            set(4, 8)
            set(5, 40)
            set(6, 40, 90)
            set(7, 60)
            set(8, 96)
            set(0x12, 64)
            tone()
            set(0x16, 127)
        case 0x0142: // Stereo Chorus
            first = 6
            second = 0x12
            set(3, 0, 2)
            set(4, 127)
            set(5, 10)
            set(6, 8)
            set(7, 111)
            set(9, 90, 90)
            set(0x12, 64)
            tone()
            set(0x16, 104)
        case 0x0143, 0x0144: // Space D, 3D Chorus
            first = 4
            second = 0x12
            let space = code == 0x0143
            set(3, space ? 32 : 10)
            set(4, 8)
            set(5, space ? 64 : 72)
            if space { set(6, 90, 90) }
            else { set(0x11, 0, 1) }
            set(0x12, 64)
            tone()
            set(0x16, space ? 96 : 80)
        case 0x0150, 0x0151: // Stereo Delay, Modulation Delay
            let mod = code == 0x0151
            first = mod ? 7 : 5
            second = 0x12
            set(3, mod ? 90 : 101)
            set(4, mod ? 108 : 116)
            feedback(5, 88)
            set(6, 0, 1)
            if mod {
                set(7, 12)
                set(8, 21)
                set(9, 90, 90)
            } else {
                set(7, 0, 1)
                set(8, 0, 1)
            }
            set(10, 127)
            set(0x12, mod ? 39 : 47)
            tone()
            set(0x16, 127)
        case 0x0152, 0x0157: // Three center/left/right taps, or 3D delay
            first = 6
            second = 0x12
            let spatial = code == 0x0157
            set(3, spatial ? 116 : 20, spatial ? 127 : 115)
            set(4, spatial ? 106 : 0, spatial ? 127 : 115)
            set(5, spatial ? 110 : 7, spatial ? 127 : 115)
            feedback(6, 80)
            set(7, spatial ? 40 : 127)
            set(8, spatial ? 64 : 127)
            set(9, spatial ? 64 : 127)
            set(10, 127)
            if spatial { set(0x11, 0, 1) }
            set(0x12, 47)
            tone()
            set(0x16, 127)
        case 0x0153: // Four taps
            first = 11
            second = 0x12
            set(3, 60, 115)
            set(4, 20, 115)
            set(5, 40, 115)
            set(6, 0, 115)
            for i in 7...10 { set(i, 127) }
            feedback(11, 80)
            set(12, 127)
            set(0x12, 47)
            tone()
            set(0x16, 127)
        case 0x0154: // Time Control Delay
            first = 3
            second = 5
            set(3, 60)
            set(4, 80)
            feedback(5, 80)
            set(6, 127)
            set(7, 64)
            set(0x12, 47)
            tone()
            set(0x16, 127)
        case 0x0155: // Room, Stage and Hall
            first = 5
            second = 0x12
            set(3, 0, 5)
            set(4, 112)
            set(5, 120)
            set(6, 104)
            set(0x12, 64)
            tone()
            set(0x16, 127)
        case 0x0156: // Gate Reverb
            first = 0x12
            second = 0x16
            set(3, 0, 3)
            set(4, 5)
            set(5, 12, 99)
            set(0x12, 41)
            tone(0, -3)
            set(0x16, 112)
        case 0x0160, 0x0161: // Dual or feedback pitch shifter
            first = 3
            let echo = code == 0x0161
            second = echo ? 5 : 7
            set(3, 71, 76, low: 40)
            set(4, echo ? 64 : 62, 114, low: 14)
            if echo {
                feedback(5, 84)
                set(6, 95)
                set(7, 2, 4)
                set(8, 64)
            } else {
                set(5, 0)
                set(6, 64)
                set(7, 59, 76, low: 40)
                set(8, 66, 114, low: 14)
                set(9, 0)
                set(10, 64)
                set(11, 2, 4)
                set(12, 64)
            }
            set(0x12, echo ? 64 : 47)
            tone(0, echo ? -6 : 0)
            set(0x16, echo ? 127 : 95)
        case 0x0170, 0x0171: // 3D Auto, Manual
            mono = true
            set(3, 64)
            if code == 0x0170 {
                first = 4
                second = 6
                set(4, 25)
                set(5, 1, 1)
                set(6, 1, 1)
            } else {
                first = 3
                second = 0x16
            }
            set(0x11, 0, 1)
            set(0x16, 127)
        case 0x0172: // Lo-Fi 1
            first = 0x12
            second = 0x15
            set(3, 1, 5)
            set(4, 5, 8)
            set(5, 1, 5)
            set(0x12, 127)
            tone()
            pan()
            set(0x16, 127)
        case 0x0173: // Lo-Fi 2
            first = 6
            second = 0x12
            set(3, 1, 5)
            set(4, 0, 2)
            set(5, 32)
            set(6, 0)
            set(7, 64)
            set(8, 0, 1)
            set(9, 127)
            set(10, 0)
            set(11, 0, 3)
            set(12, 127)
            set(13, 0)
            set(14, 0, 1)
            set(15, 127)
            set(16, 0)
            set(0x11, 1, 1)
            set(0x12, 127)
            tone()
            pan()
            set(0x16, 127)
        case 0x0200...0x020b:
            series(code)
        case 0x0300, 0x020c:
            // Text on p.77 and the later SC-8850 agree on 03 00.
            // Accept 02 0C as well, from the SC-88Pro effect list.
            mono = true
            first = 3
            second = 0x13
            set(3, 13)
            set(4, 1, 1)
            midEQ(5, frequency: 72)
            rotary(10)
            set(0x16, 96)
        case 0x0400...0x0405:
            guitar(code)
        case 0x0406:
            rhodes()
        case 0x0500:
            keyboard()
        case 0x1100...0x1108:
            parallel(code)
        default: supported = false
        }
    }

    func valid(_ address: Int, _ value: Int) -> Bool {
        guard (0...127).contains(value) else { return false }
        switch address {
        case 3...0x16:
            return maximum[address] != 0 && (Int(minimum[address])...Int(maximum[address])).contains(value)
        case 0x17...0x19, 0x1c, 0x1e: return true
        case 0x1b, 0x1d: return value <= 0x61
        case 0x1f: return value <= 1
        default: return false
        }
    }

    func acceptsStored(_ address: Int, _ value: Int) -> Bool {
        // Unused fields must remain zero. A nonzero minimum, e.g. 52
        // for a bipolar gain, must still be enforced on a zero byte.
        if value == 0 { return minimum[address] == 0 }
        return valid(address, value)
    }

    // Apply a percentage of the whole range of the destination relative
    // to the patch value. Parameter edits never accumulate modulation.
    func apply(_ p: inout SIMD32<UInt8>, _ target: Int, slot: Int) {
        if target == 0 { return }
        let source = p[0x1b + slot * 2]
        if source == 0 { return }
        let depth = Int(p[0x1c + slot * 2] ^ 64) - 64
        if depth == 0 { return }
        let bend = source == 0x61
        let raw = bend ? Int(p[slot] ^ 64) - 64 : Int(p[slot])
        if raw == 0 { return }
        let denominator = (depth < 0 ? 64 : 63) * (bend ? (raw < 0 ? 64 : 63) : 127)
        let lo = Int(minimum[target]), hi = Int(maximum[target])
        let scaled = raw * depth * (hi - lo)
        let delta = (scaled + (scaled < 0 ? -denominator : denominator) / 2) / denominator
        let inverted = feedbackFields & (1 << target) != 0 && depth < 0 && p[target] == 127
        let start = inverted ? 128 : Int(p[target])
        p[target] = UInt8(min(hi, max(lo, start + delta)))
    }
}

// Cascades reuse address groups. Only fields present on the current
// program are writable, including holes between the two stages.
extension GSProgram {
    private mutating func midEQ(_ i: Int, frequency: Int, low: Int = 0, middle: Int = 0, high: Int = 0) {
        gain(i, low)
        set(i + 1, frequency)
        set(i + 2, 1, 4)
        gain(i + 3, middle)
        gain(i + 4, high)
    }

    private mutating func rotary(_ i: Int) {
        set(i, 6)
        set(i + 1, 113)
        set(i + 2, 24)
        set(i + 3, 127)
        set(i + 4, 17)
        set(i + 5, 120)
        set(i + 6, 88)
        set(i + 7, 64)
        set(i + 8, 96)
        set(i + 9, 0)
    }

    private mutating func echoStage() {
        set(8, 111)
        feedback(9, 80)
        set(10, 127)
        set(12, 47)
    }

    private mutating func firstModulation(_ code: UInt16) {
        let flange = code == 0x020a || code == 0x1101
        set(3, flange || code == 0x1102 ? 16 : 10)
        set(4, flange ? 11 : (code == 0x0209 ? 9 : 8))
        set(5, flange ? 24 : 120)
        if flange { feedback(6, 104) }
        set(7, 64)
    }

    private mutating func series(_ code: UInt16) {
        let n = Int(code - 0x0200)
        second = 12
        if n < 6 {
            first = 4
            mono = true
            set(3, 48)
            set(4, 64)
            set(5, n < 3 ? 1 : 3, 3)
            set(6, 1, 1)
        } else if n < 9 {
            first = 3
            set(3, 64)
            set(4, 127)
        } else {
            first = n == 10 ? 6 : 7
            firstModulation(code)
        }
        switch n {
        case 0, 3, 6:
            set(8, n == 6 ? 64 : 10)
            set(9, 8)
            set(10, n == 6 ? 101 : 72)
            set(12, 64)
        case 1, 4, 7, 11:
            set(8, n == 4 ? 11 : 16)
            set(9, 11)
            set(10, n == 1 ? 40 : 24)
            feedback(11, 104)
            set(12, n == 11 ? 64 : n == 7 ? 47 : 31)
        default: echoStage()
        }
        tone()
        let levels = SIMD16<UInt8>(80,80,80,72,72,72,80,96,88,127,127,112,0,0,0,0)
        set(0x16, Int(levels[n]))
    }
}

extension GSProgram {
    private mutating func phaser(_ i: Int, speed: Int = 16) {
        set(i, 36)
        set(i + 1, speed)
        set(i + 2, 64)
        set(i + 3, 16)
        set(i + 4, 127)
    }

    private mutating func parallel(_ code: UInt16) {
        let n = Int(code - 0x1100)
        // Independent pans and levels for the two processors.
        set(0x12, 64)
        set(0x13, (3...6).contains(n) ? 96 : 127)
        set(0x14, 64)
        set(0x15, n == 3 ? 84 : 127)
        set(0x16, n <= 1 ? 96 : n == 2 ? 88 : 127)
        first = n <= 2 ? 7 : 4
        switch n {
        case 0...2:
            firstModulation(code)
        case 3...6:
            set(3, 0, 1)
            set(4, 48)
            set(5, 1, 3)
            set(6, 1, 1)
        default: phaser(3)
        }
        switch n {
        case 0, 1:
            second = 12
            echoStage()
            if n == 0 { set(12, 39) }
        case 2:
            second = 12
            set(8, 16)
            set(9, 11)
            set(10, 24)
            feedback(11, 104)
            set(12, 64)
        case 3:
            second = 9
            set(8, 1, 1)
            set(9, 76)
            set(10, 3, 3)
            set(11, 1, 1)
        case 4, 7:
            second = 17
            rotary(8)
        case 5:
            second = 9
            phaser(8)
        default:
            second = 10
            set(8, 0, 1)
            set(9, 0)
            set(10, 68)
            set(11, 62)
            set(12, 40)
            set(13, 72)
            set(14, 1, 1)
        }
    }
}

extension GSProgram {
    private mutating func compressor(_ attack: Int, _ sustain: Int, _ level: Int) {
        set(3, attack)
        set(4, sustain)
        set(5, level)
        set(6, 1, 1)
    }

    private mutating func guitar(_ code: UInt16) {
        mono = true
        first = 8
        second = 21
        let bass = code == 0x0405
        let cabinet = code == 0x0401 || bass
        if code <= 0x0402 || bass {
            set(7, 0, 1)
            set(8, bass ? 48 : 80)
            set(9, 1, bass ? 2 : 3)
            set(10, 1, 1)
            set(cabinet ? 11 : 13, 1, 1)
        }
        let cf = cabinet ? 17 : code == 0x0403 ? 12 : 14
        set(cf, 0, 1)
        set(cf + 1, bass ? 5 : 8)
        let depth = SIMD8<UInt8>(30,96,127,40,20,20,0,0)
        let mix = SIMD8<UInt8>(40,127,50,100,100,64,0,0)
        let levels = SIMD8<UInt8>(110,80,88,95,76,76,0,0)
        let n = Int(code - 0x0400)
        set(cf + 2, Int(depth[n]))
        feedback(cf + 3, n == 2 ? 89 : n == 3 ? 79 : 102)
        set(cf + 4, Int(mix[n]))
        set(22, Int(levels[n]))
        switch code {
        case 0x0400:
            compressor(100, 80, 100)
            gain(11, 5)
            gain(12, 10)
            shortEcho(60, 34, 15)
        case 0x0401:
            compressor(70, 127, 90)
            midEQ(12, frequency: 56, middle: 5, high: -10)
        case 0x0402:
            first = 4
            second = 8
            set(3, 0, 1)
            set(4, 60)
            set(5, 10)
            set(6, 1, 1)
            gain(11)
            gain(12)
            shortEcho(32, 64, 30)
        case 0x0403:
            first = 16
            second = 20
            compressor(50, 127, 75)
            midEQ(7, frequency: 56, middle: 5)
            set(17, 24)
            set(18, 40)
            set(19, 127)
            set(20, 30)
        case 0x0404:
            first = 4
            set(3, 0, 1)
            set(4, 55)
            set(5, 40)
            set(6, 29)
            set(7, 80)
            set(8, 1, 1)
            midEQ(9, frequency: 72)
            shortEcho(6, 15, 80)
        default:
            compressor(72, 100, 75)
            midEQ(12, frequency: 72, low: 2, middle: 4)
        }
    }

    private mutating func shortEcho(_ time: Int, _ feedback: Int, _ mix: Int) {
        set(19, time)
        set(20, feedback)
        set(21, mix)
    }

    private mutating func rhodes() {
        first = 19
        second = 20
        set(3, 64)
        set(4, 64)
        phaser(5)
        set(7, 32)
        set(9, 64)
        set(10, 0, 1)
        set(11, 127)
        set(12, 10)
        set(13, 8)
        set(14, 64)
        feedback(15, 104)
        set(16, 127)
        set(17, 0, 1)
        set(18, 0, 4)
        set(19, 60)
        set(20, 64)
        set(21, 1, 1)
        set(22, 127)
    }

    private mutating func keyboard() {
        first = 3
        second = 4
        set(3, 50)
        set(4, 19)
        midEQ(5, frequency: 56, low: 3, middle: 5, high: -3)
        set(10, 71, 76, low: 40)
        set(11, 64, 114, low: 14)
        set(12, 2, 4)
        set(13, 38)
        phaser(14, speed: 8)
        set(16, 90)
        set(17, 80)
        set(18, 75)
        shortEcho(20, 64, 40)
        set(22, 96)
    }
}
