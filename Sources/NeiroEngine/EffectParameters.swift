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
        case 0x30...0x32, 0x34...0x37, 0x39, 0x51:
            var edits = returns.settings
            let byte = UInt8(value)
            switch address {
            case 0x30 where value < 8:
                // Macros recall a complete program. Character edits alone
                // leave the other parameters, including time, intact.
                let time = SIMD8<UInt8>(32, 42, 50, 56, 64, 60, 58, 68)
                edits.character = byte
                edits.time = time[value]
                edits.feedback = value >= 6 ? 64 : 0
                edits.preDelay = 0
                edits.reverbLPF = 0
                edits.roomToChorus = 0
                settings.roomLevel = 1
            case 0x31 where value < 8: edits.character = byte
            case 0x32 where value < 8: edits.reverbLPF = byte
            case 0x34: edits.time = byte
            case 0x35: edits.feedback = byte
            case 0x36: edits.roomToChorus = byte
            case 0x37: edits.preDelay = byte
            case 0x39 where value < 8: edits.chorusLPF = byte
            case 0x51 where value < 8: edits.delayLPF = byte
            default: return
            }
            if address == 0x30 || address == 0x31 || address == 0x34 {
                let rooms = SIMD8<Float>(0.79, 0.86, 0.92, 0.97, 1, 0.94, 1, 1)
                let scale = Float(Int(edits.time) - 64) * (edits.time < 64 ? 0.00625 : 0.0039)
                settings.feedback = rooms[Int(edits.character)] * (1 + scale)
            }
            setReturns(edits)
        case 0x33: settings.roomLevel = x / 64
        case 0x38 where value < 8:
            var edits = returns.settings
            edits.chorusLPF = 0
            setReturns(edits)
            settings.chorusLevel = 1
            settings.chorusToRoom = 0
            settings.chorusToDelay = 0
            // The last two programs are stationary short delays.
            let delay = SIMD8<Float>(48, 65, 80, 95, 55, 20, 110, 127)
            let depth = SIMD8<Float>(8, 13, 19, 25, 14, 20, 0, 0)
            let speed = SIMD8<Float>(2, 4, 3, 5, 2, 6, 0, 0)
            let amount = SIMD8<Float>(0, 5, 8, 12, 75, 98, 0, 85)
            settings.chorusDelay = delay[value] * 0.0002
            settings.chorusRate = speed[value] * 0.2
            settings.chorusDepth = depth[value] / 127 * 0.02
            settings.chorusFeedback = amount[value] / 127 * 0.9
        case 0x3a: settings.chorusLevel = x / 64
        case 0x3b: settings.chorusFeedback = unit * 0.9
        case 0x3c: settings.chorusDelay = 0.0002 * x
        case 0x3d: settings.chorusRate = x * 0.2
        case 0x3e: settings.chorusDepth = unit * 0.02
        case 0x3f: settings.chorusToRoom = unit
        case 0x40: settings.chorusToDelay = unit
        case 0x50:
            if value <= 9 {
                var edits = returns.settings
                edits.delayLPF = 0
                setReturns(edits)
                settings.delayLevel = 1
                let stereo = (4...7).contains(value) || value == 9
                let seconds = SIMD16<Float>(0.34, 0.22, 0.44, 0.64, 0.28, 0.36, 0.48, 0.6,
                                            0.3, 0.4, 0, 0, 0, 0, 0, 0)
                settings.delayTime = seconds[value]
                settings.leftRatio = stereo ? 0.5 : 1 / 24
                settings.rightRatio = stereo ? 1 : 1 / 24
                settings.leftLevel = stereo ? 1 : 0
                settings.rightLevel = settings.leftLevel
                settings.centerLevel = stereo ? 0 : 1
                settings.delayFeedback = value == 9 ? 0.65 : 16 / 68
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
        case 0x00...0x0b, 0x10...0x15, 0x20...0x2b, 0x30...0x35: system.parameter(address, value)
        case 0x0c: settings.roomLevel = x / 64
        case 0x0d where value != 0: settings.returnPan = (x - 64) / 63
        case 0x2c: settings.chorusLevel = x / 64
        case 0x2d where value != 0: settings.chorusPan = (x - 64) / 63
        case 0x2e: settings.chorusToRoom = x / 64
        default: xg.parameter(address, value)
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
