// SPDX-License-Identifier: MIT

// Rate-independent settings. Keep times in units of 0.1 ms even at low
// sample rates where a fractional delay may be shorter than one frame.
struct VariationSettings: Equatable {
    var type = 5, part = 127, inputs = 2
    var system = false
    var level: Float = 1, pan: Float = 0, toRoom: Float = 0, toChorus: Float = 0
    var dry: Float = 1, wet: Float = 1, damping: Float = 1, extra: Float = 1
    var times = SIMD4<UInt16>(2500, 3750, 3400, 3750)
    var feedback = SIMD2<Float>(repeating: 0.25)
}

// XG Variation receives a shared send (CC94) or replaces one part's dry
// path. Only one connection exists, even when both MIDI ports are active.
struct Variation {
    // In GS mode the insertion processor borrows this buffer. A mode
    // change invalidates both histories before either can read it.
    let history: UnsafeMutableBufferPointer<SIMD2<Float>>
    private let rate: Double
    private var pos = 0, filled = 0, tail = 0
    private var left = 0.0, right = 0.0, secondL = 0.0, secondR = 0.0
    private var low = SIMD2<Float>.zero
    private var shift = 0, mix = SIMD2<Float>(repeating: 1)
    private(set) var settings = VariationSettings()

    init(rate: Double, storage: Storage, maximum: Double = 1.486) throws {
        self.rate = rate
        history = try storage.buffer(repeating: .zero, count: Int(rate * maximum) + 2)
        setTimes()
    }

    var enabled: Bool { (5...8).contains(settings.type) }
    var hasTail: Bool { tail != 0 }

    mutating func clear() {
        // Invalidate old taps without traversing the delay memory.
        pos = 0
        filled = 0
        tail = 0
        low = .zero
    }

    mutating func restore(_ settings: VariationSettings) {
        clear()
        self.settings = settings
        shift = 0
        setTimes()
    }

    private mutating func setTimes() {
        left = max(1, Double(settings.times[0]) * rate / 10_000)
        right = max(1, Double(settings.times[1]) * rate / 10_000)
        secondL = max(1, Double(settings.times[2]) * rate / 10_000)
        secondR = max(1, Double(settings.times[3]) * rate / 10_000)
    }

    private mutating func program(_ value: Int) {
        clear()
        settings.type = value
        shift = 0
        settings.times = value >= 7 ? SIMD4(2500, 3300, 1250, 1650) : SIMD4(2500, 3750, 3400, 3750)
        setTimes()
        settings.feedback = .init(repeating: 0.25)
        settings.extra = value == 7 ? 0.5 : 1
        settings.inputs = 2
        settings.dry = 1
        settings.wet = 1
        settings.damping = 1
        if enabled {
            var defaults = XGProgram()
            defaults.select(value, 0)
            for id in 1...10 where defaults.accepts(id, defaults[id]) {
                parameter(id, defaults[id])
            }
        }
    }

    private mutating func parameter(_ id: Int, _ value: Int) {
        // Parameters 1..10 always arrive as two bytes.
        let type = settings.type
        let time = id == 1 || (type == 7 ? (id == 3 || id == 6 || id == 7) :
                              (id == 2 || (type <= 6 && (id == 3 || id == 4))))
        if time {
            guard value > 0 && value <= (type >= 7 ? 7430 : 14860) else { return }
            let tap = type == 7 ? (id == 1 ? 0 : id == 3 ? 1 : id - 4) : id - 1
            settings.times[tap] = UInt16(value)
            setTimes()
            return
        }
        if value > 127 { return }
        let amount = Float(value - 64) / 68
        if id == 10 && value != 0 {
            shift = 0
            settings.dry = min(1, Float(127 - value) / 63)
            settings.wet = min(1, Float(value - 1) / 63)
        } else if id == (type == 5 ? 7 : type == 6 ? 6 : 5) {
            if (1...10).contains(value) { settings.damping = Float(value) * 0.1 }
        } else if type == 5 || type == 6 {
            if id == 5 && value != 0 { settings.feedback = .init(repeating: amount) }
            if id == 6 && type == 5 { settings.extra = Float(value) / 127 }
        } else if type == 7 {
            if id == 2 && value != 0 { settings.feedback.x = amount }
            if id == 4 && value != 0 { settings.feedback.y = amount }
            if id == 8 { settings.extra = Float(value) / 127 }
        } else if type == 8 {
            if id == 3 && value != 0 { settings.feedback = .init(repeating: amount) }
            if id == 4 && value <= 2 { settings.inputs = value }
        }
    }

    mutating func set(_ address: Int, _ value: Int) {
        if (0x42...0x54).contains(address) && address & 1 == 0 {
            parameter((address - 0x40) / 2, value)
            return
        }
        switch address {
        case 0x40: program(value & 127 != 0 ? 0 : value >> 7)
        case 0x56: settings.level = Float(value) / 64
        case 0x57: if value != 0 { settings.pan = Float(value - 64) / 63 }
        case 0x58: settings.toRoom = Float(value) / 64
        case 0x59: settings.toChorus = Float(value) / 64
        case 0x5a:
            if value <= 1 && settings.system != (value != 0) {
                settings.system = value != 0
                clear()
            }
        case 0x5b:
            if (value < 32 || value == 127) && settings.part != value {
                settings.part = value
                if !settings.system { clear() }
            }
        default: break
        }
    }

    @inline(__always)
    private func tap(_ distance: Double, _ side: Int) -> Float {
        let whole = Int(distance)
        if whole > filled { return 0 }
        let i = pos >= whole ? pos - whole : pos + history.count - whole
        let newer = history[i][side]
        let older = whole == filled ? 0 : history[i == 0 ? history.count - 1 : i - 1][side]
        return newer.plusProduct(older - newer, Float(distance - Double(whole)))
    }

    private mutating func delay(_ input: SIMD2<Float>) -> SIMD2<Float> {
        var input = input, loop = SIMD2<Float>.zero
        let output: SIMD2<Float>
        switch settings.type {
        case 5: // L, C, R taps with a shared feedback time.
            input.x = 0.5 * (input.x + input.y)
            let center = tap(secondL, 0) * settings.extra
            output = .init(tap(left, 0) + center, tap(right, 0) + center)
            loop.x = tap(secondR, 0)
        case 6:
            output = .init(tap(left, 0), tap(right, 1))
            loop = .init(tap(secondL, 0), tap(secondR, 1))
        case 7: // Echo with two output taps per side.
            loop = .init(tap(left, 0), tap(right, 1))
            output = .init(loop.x.plusProduct(settings.extra, tap(secondL, 0)),
                           loop.y.plusProduct(settings.extra, tap(secondR, 1)))
        default:
            if settings.inputs == 0 { input.y = 0 }
            if settings.inputs == 1 { input.x = 0 }
            loop = .init(tap(right, 1), tap(left, 0))
            output = loop
        }
        low.x = low.x.plusProduct(settings.damping, loop.x - low.x)
        low.y = low.y.plusProduct(settings.damping, loop.y - low.y)
        history[pos] = .init(input.x.plusProduct(settings.feedback.x, low.x),
                             input.y.plusProduct(settings.feedback.y, low.y))
        pos += 1
        if pos == history.count { pos = 0 }
        if filled < history.count { filled += 1 }
        return output
    }

    mutating func wet(_ input: SIMD2<Float>) -> SIMD2<Float> {
        if input.x != 0 || input.y != 0 { tail = Int(rate * 10) }
        if tail == 0 { return .zero }
        let result = delay(input)
        tail -= 1
        if tail == 0 { clear() }
        return 0.5 * result
    }

    mutating func control(_ value: Int) {
        if value == shift { return }
        shift = value
        if value != 0 {
            let code = settings.wet < 1 ? 1 + Int((63 * settings.wet).rounded()) : 127 - Int((63 * settings.dry).rounded())
            let u = min(127, max(1, code + value))
            mix = SIMD2(min(1, Float(127 - u) / 63), min(1, Float(u - 1) / 63))
        }
    }

    func mixed(_ input: SIMD2<Float>, _ out: SIMD2<Float>) -> SIMD2<Float> {
        let dry = shift == 0 ? settings.dry : mix.x
        let wet = shift == 0 ? settings.wet : mix.y
        return .init((out.x * wet).plusProduct(input.x, dry), (out.y * wet).plusProduct(input.y, dry))
    }
}
