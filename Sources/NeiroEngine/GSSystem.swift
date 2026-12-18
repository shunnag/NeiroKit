// SPDX-License-Identifier: MIT
import Darwin

// Other GS levels, rates and send values already have fields in the
// original snapshot. Keep the remaining controls in their MIDI units.
struct GSReturnSettings: Equatable {
    static let size = 8
    var character: UInt8 = 4
    var time: UInt8 = 64
    var feedback: UInt8 = 0
    var preDelay: UInt8 = 0
    var reverbLPF: UInt8 = 0
    var chorusLPF: UInt8 = 0
    var delayLPF: UInt8 = 0
    var roomToChorus: UInt8 = 0
}

// Only previously written frames can be read. Changing programs and
// resetting a port invalidate the history in constant time.
private struct ReturnLine {
    private let buffer: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var position = 0, filled = 0

    init(_ capacity: Int, _ storage: Storage) throws {
        buffer = try storage.allocate(Float.self, count: capacity)
        self.capacity = capacity
    }

    mutating func clear() {
        position = 0
        filled = 0
    }

    @inline(__always)
    func tap(_ frames: Int) -> Float {
        if frames > filled { return 0 }
        return buffer[position >= frames ? position - frames : position + capacity - frames]
    }

    @inline(__always)
    mutating func append(_ sample: Float) {
        buffer[position] = sample
        if filled < capacity { filled += 1 }
        position += 1
        if position == capacity { position = 0 }
    }
}

// A pre-filter belongs to the *input* of an effect. In particular, editing
// it must not recolor earlier echoes or the dry attacks of playing notes.
private struct ReturnFilter {
    private var gain: Float = 0, low: Float = 0

    mutating func set(_ amount: Float) {
        gain = amount
        if amount == 0 { clear() }
    }

    mutating func clear() { low = 0 }

    @inline(__always)
    mutating func apply(_ x: Float) -> Float {
        if gain == 0 { return x }
        low = low.plusProduct(gain, x - low)
        if abs(low) < 1e-25 { low = 0 }
        return low
    }
}

struct GSReturns {
    private let rate: Double
    private let corners: SIMD8<Float>
    private let repeatCounts: UnsafePointer<UInt8>
    private var roomFilter = ReturnFilter(), chorusFilter = ReturnFilter(), delayFilter = ReturnFilter()
    private var early, repeatLine: ReturnLine
    private var pre = 0, spacing = 0, interval = 1
    private var reflection: Float = 0, feedback: Float = 0
    private(set) var settings = GSReturnSettings()
    private(set) var processing = false
    private(set) var duration = 0

    init(_ rate: Double, _ storage: Storage) throws {
        self.rate = rate
        // Pre-delay <= 127 ms plus two early taps <= 36 ms.
        early = try ReturnLine(Int(rate * 0.164) + 4, storage)
        // Two independent taps, at most 645 ms apart.
        repeatLine = try ReturnLine(Int(rate * 1.29) + 4, storage)
        var table = SIMD8<Float>.zero
        for i in 1...7 {
            let frequency = min(rate * 0.36, 14_000) * exp2(-Double(i - 1) * 0.75)
            table[i] = Float(1 - exp(-2 * Double.pi * frequency / rate))
        }
        corners = table
        // Avoid logarithms on the render thread when MIDI changes a program.
        let repeats = try storage.allocate(UInt8.self, count: 128)
        repeats[0] = 0
        for i in 1...127 {
            let gain = Float(i) * (0.90 / 127)
            repeats[i] = UInt8(ceil(log(0.0001) / log(Double(gain))))
        }
        repeatCounts = UnsafePointer(repeats)
    }

    mutating func clear() {
        early.clear()
        repeatLine.clear()
        roomFilter.clear()
        chorusFilter.clear()
        delayFilter.clear()
    }

    // Recompute outside the sample loop. The manual defines pre-delay
    // in ms, but the room geometry and the echo time curve are estimates.
    mutating func configure(_ s: GSReturnSettings) {
        if s.character != settings.character {
            early.clear()
            repeatLine.clear()
        }
        settings = s
        processing = s.character != 4 || s.preDelay != 0 || s.reverbLPF != 0 ||
            s.chorusLPF != 0 || s.delayLPF != 0 || s.roomToChorus != 0
        roomFilter.set(corners[Int(s.reverbLPF)])
        chorusFilter.set(corners[Int(s.chorusLPF)])
        delayFilter.set(corners[Int(s.delayLPF)])
        pre = Int((Double(s.preDelay) * rate / 1000).rounded())
        let distances = SIMD8<Double>(0.0031, 0.0059, 0.0087, 0.0179, 0, 0.0017, 0, 0)
        spacing = Int((distances[Int(s.character)] * rate).rounded())
        if pre == 0 && spacing == 0 { early.clear() }
        reflection = s.character == 5 ? -0.46 : 0.32
        interval = Int((Double(10 + 5 * Int(s.time)) * rate / 1000).rounded())
        feedback = Float(s.feedback) * (0.90 / 127)
        // Leave room for echoes down to -80 dB at the current feedback.
        duration = pre + interval * (Int(repeatCounts[Int(s.feedback)]) + 2)
    }

    @inline(__always)
    mutating func chorus(_ x: Float) -> Float { chorusFilter.apply(x) }

    @inline(__always)
    mutating func delay(_ x: Float) -> Float { delayFilter.apply(x) }

    @inline(__always)
    mutating func room(_ x: Float) -> Float {
        let input = roomFilter.apply(x)
        if pre == 0 && spacing == 0 { return input }
        var value = pre == 0 ? input : early.tap(pre)
        if spacing != 0 {
            let a = early.tap(pre + spacing), b = early.tap(pre + 2 * spacing)
            value = (0.82 * value).plusProduct(a - 0.5 * b, reflection)
        }
        early.append(input)
        return value
    }

    var echo: Bool { settings.character >= 6 }

    // On the SC-55 each return can feed the other. Bound the complete
    // loop gain including the two internal feedback paths. A send in
    // only one direction keeps the full requested level.
    func toChorus(_ s: EffectSettings) -> Float {
        guard settings.roomToChorus != 0 else { return 0 }
        let requested = Float(settings.roomToChorus) / 127
        var send = s.chorusToRoom
        if s.delayEnabled {
            let taps = s.centerLevel + 0.5 * (s.leftLevel + s.rightLevel)
            send += s.chorusToDelay * s.delayToRoom * 0.5 * s.delayLevel * taps / (1 - abs(s.delayFeedback))
        }
        if send == 0 { return requested }
        let roomGain: Float
        if echo {
            roomGain = 0.5 / (1 - feedback)
        } else {
            // Only the first and fourth reflections survive summing to mono.
            let earlyGain = spacing == 0 ? 1 : 0.82 + 1.5 * abs(reflection)
            roomGain = earlyGain * 0.17 * (1 / (1 - 0.76 * s.feedback) + 1 / (1 - 0.66 * s.feedback))
        }
        let gain = 0.45 * s.chorusLevel * send * s.roomLevel * roomGain
        return gain == 0 ? requested : min(requested, (0.95 - abs(s.chorusFeedback)) / gain)
    }

    // Reverb characters 6 and 7 use the reverb send and level. Keep
    // CC94's three-tap delay and its feedback state entirely separate.
    mutating func echoes(_ x: Float, _ level: Float, _ left: inout Float, _ right: inout Float) -> Float {
        let first = repeatLine.tap(interval)
        let gain = level * 0.5
        if settings.character == 7 {
            let second = repeatLine.tap(2 * interval)
            repeatLine.append(x.plusProduct(second, feedback * feedback))
            left = left.plusProduct(first, gain)
            right = right.plusProduct(second, gain * feedback)
            return (first + second * feedback) * (0.5 * gain)
        } else {
            repeatLine.append(x.plusProduct(first, feedback))
            left = left.plusProduct(first, gain)
            right = right.plusProduct(first, gain)
            return first * gain
        }
    }
}
