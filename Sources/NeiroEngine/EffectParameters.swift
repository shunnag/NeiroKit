// SPDX-License-Identifier: MIT

// GS delay time is a piecewise linear index in milliseconds.
private func centerTime(_ n: Int) -> Float {
    let ms: Float = switch n {
    case ...20: Float(n) * 0.1
    case ...35: Float(2).plusProduct(Float(n - 20), 0.2)
    case ...45: 5 + Float(n - 35) * 0.5
    case ...55: 10 + Float(n - 45)
    case ...70: 20 + Float(n - 55) * 2
    case ...80: 50 + Float(n - 70) * 5
    case ...90: 100 + Float(n - 80) * 10
    case ...105: 200 + Float(n - 90) * 20
    default: 500 + Float(n - 105) * 50
    }
    return ms / 1000
}

extension Effects {
    mutating func gsParameter(_ address: Int, _ value: Int) {
        let x = Float(value), unit = x / 127
        switch address {
        case 0x30, 0x31:
            let rooms = SIMD8<Float>(0.62, 0.70, 0.78, 0.90, 1, 0.93, 0.80, 0.82)
            if value < 8 { settings.feedback = rooms[value] }
        case 0x33: settings.roomLevel = x / 64
        case 0x34: settings.feedback = Float(0.75).plusProduct(0.5, unit)
        case 0x38:
            if value <= 7 {
                settings.chorusDelay = value == 5 ? 0.004 : 0.016
                settings.chorusRate = Float(0.35).plusProduct(x, 0.15)
                settings.chorusFeedback = value >= 5 ? 0.45 : 0.05
            }
        case 0x3a: settings.chorusLevel = x / 64
        case 0x3b: settings.chorusFeedback = unit * 0.9
        case 0x3c: settings.chorusDelay = 0.0002 * x
        case 0x3d: settings.chorusRate = x * 0.2
        case 0x3e: settings.chorusDepth = unit * 0.02
        case 0x3f: settings.chorusToRoom = unit
        case 0x40: settings.chorusToDelay = unit
        case 0x50:
            if value <= 9 {
                let stereo = (4...7).contains(value) || value == 9
                let seconds = SIMD16<Float>(0.34, 0.22, 0.44, 0.64, 0.28, 0.36, 0.48, 0.6,
                                            0.3, 0.4, 0, 0, 0, 0, 0, 0)
                settings.delayTime = seconds[value]
                settings.leftRatio = 0.5
                settings.rightRatio = 1
                settings.leftLevel = stereo ? 1 : 0
                settings.rightLevel = settings.leftLevel
                settings.centerLevel = stereo ? 0 : 1
                settings.delayFeedback = value == 9 ? 0.65 : 0.25
                settings.delayToRoom = value == 8 ? 1 : 0
            }
        case 0x52: if (1...115).contains(value) { settings.delayTime = centerTime(value) }
        case 0x53: if (1...120).contains(value) { settings.leftRatio = x / 24 }
        case 0x54: if (1...120).contains(value) { settings.rightRatio = x / 24 }
        case 0x55: settings.centerLevel = unit
        case 0x56: settings.leftLevel = unit
        case 0x57: settings.rightLevel = unit
        case 0x58: settings.delayLevel = x / 64
        case 0x59: settings.delayFeedback = (x - 64) / 68
        case 0x5a: settings.delayToRoom = unit
        default: break
        }
    }

    mutating func xgParameter(_ address: Int, _ value: Int) {
        let x = Float(value)
        switch address {
        case 0x00: settings.reverbType = value >> 7
        case 0x02: settings.feedback = 0.75 + 0.5 * x / 127
        case 0x0c: settings.roomLevel = x / 64
        case 0x0d: settings.returnPan = ((x - 64) / 63).clamped(-1, 1)
        case 0x20: settings.chorusType = value >> 7
        case 0x22: settings.chorusRate = x * 0.06
        case 0x23: settings.chorusDepth = x * 0.0001
        case 0x24: settings.chorusFeedback = ((x - 64) / 63).clamped(-1, 1) * 0.9
        case 0x2c: settings.chorusLevel = x / 64
        case 0x2d: settings.chorusPan = ((x - 64) / 63).clamped(-1, 1)
        case 0x2e: settings.chorusToRoom = x / 64
        default: variation.set(address, value)
        }
    }

    // Approximate the four MT-32 reverb families with stereo room and
    // delay lines. Preserve discrete values for independent parameter edits.
    mutating func setMTReverb(_ values: SIMD4<UInt8>) {
        let mode = Int(values[0]), time = Float(values[1]), level = Float(values[2])
        if mtReverb[0] != values[0] { clearShared() }
        mtReverb = values
        settings.delayEnabled = mode == 3
        settings.chorusType = 0
        settings.reverbType = mode == 3 ? 0 : mode + 1
        settings.roomLevel = level / 5
        let base = SIMD4<Float>(0.60, 0.83, 0.72, 0)
        settings.feedback = base[mode].plusProduct(time, 0.05)
        settings.delayLevel = level / 7
        settings.delayTime = Float(0.07).plusProduct(0.04, time)
        settings.delayFeedback = 0.32
        settings.leftRatio = 0.64
        settings.rightRatio = 1.28
        settings.leftLevel = 0.55
        settings.rightLevel = 0.55
    }
}
