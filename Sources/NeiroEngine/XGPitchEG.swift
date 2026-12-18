// SPDX-License-Identifier: MIT
import Darwin

// MU100 Multi Part 08 nn 69...6C. The four offsets are MIDI settings,
// independent of the SF2 modulation envelope and portamento. The manual
// specifies direction and neutral values, but no universal pitch/time
// curve. Approximate a two-octave excursion and a 40 ms center time.
struct XGPitchEG: Equatable {
    var data = SIMD4<UInt8>(repeating: 64)

    var initial: Float { Float(Int(data[0]) - 64) * 37.5 }
    var release: Float { Float(Int(data[2]) - 64) * 37.5 }

    func frames(_ rate: Double, releasing: Bool) -> UInt32 {
        let offset = Int(data[releasing ? 3 : 1]) - 64
        return max(1, UInt32((rate * 0.04 * exp2(Double(offset) / 10)).rounded()))
    }
}

struct XGPitchSweep {
    private(set) var end: UInt64 = 0
    private var duration: UInt32 = 0
    private var start: Float = 0
    private var target: Float = 0

    mutating func attack(_ settings: XGPitchEG, _ rate: Double, _ onset: UInt32) {
        start = settings.initial
        duration = settings.frames(rate, releasing: false)
        end = UInt64(onset) + UInt64(duration)
        target = 0
    }

    mutating func release(_ settings: XGPitchEG, _ rate: Double, _ age: UInt64) {
        // Release may interrupt the attack. Start at the current bend,
        // including the time spent held by the sustain pedal.
        start = Float(cents(age))
        duration = settings.frames(rate, releasing: true)
        end = age &+ UInt64(duration)
        target = settings.release
    }

    func cents(_ age: UInt64) -> Double {
        if age >= end { return Double(target) }
        let remaining = min(end - age, UInt64(duration))
        return Double(target).plusProduct(Double(start - target), Double(remaining) / Double(duration))
    }
}
