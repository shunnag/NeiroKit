// SPDX-License-Identifier: MIT
import Darwin

// Prewarp at the synth's sample rate. A program change, DT1 update or
// controller message on the audio thread only has to select an entry.
struct GSCurves {
    private let values: UnsafeBufferPointer<Double>

    init(_ rate: Double, _ storage: Storage) throws {
        let eq = SIMD16<UInt16>(200,250,315,400,500,630,800,1000,
                                1250,1600,2000,2500,3150,4000,5000,6300)
        let speaker = SIMD8<UInt16>(220,150,95,65,3800,5100,6300,7600)
        let filter = SIMD16<UInt16>(250,315,400,500,630,800,1000,1250,
                                    1600,2000,2500,3150,4000,5000,6300,8000)
        let data = try storage.buffer(repeating: 0.0, count: 40 + 128)
        for i in data.indices {
            let hz: Double
            switch i {
            case ..<16: hz = Double(eq[i])
            case ..<24: hz = Double(speaker[i - 16])
            case ..<40: hz = Double(filter[i - 24])
            default:
                let n = i - 40
                hz = Double(n <= 20 ? 100 + n * 10 :
                    n <= 55 ? 300 + (n - 20) * 20 : min(8000, 1000 + (n - 55) * 100))
            }
            data[i] = tan(Double.pi * min(0.475, hz / rate))
        }
        values = .init(data)
    }

    func eq(_ n: UInt8) -> Double { values[Int(n >> 3)] }
    func amp(_ n: UInt8, high: Bool) -> Double { values[(high ? 20 : 16) + Int(n)] }
    func cutoff(_ n: UInt8) -> Double { values[24 + Int(n >> 3)] }
    func manual(_ n: UInt8) -> Double { values[40 + Int(n)] }
}

// Effect data table 6. MIDI 00...63 uses 0.05 Hz steps, 64...77
// uses 0.1 Hz steps, then 0.5 Hz up to 10 Hz (hexadecimal ranges).
func gsRate(_ value: UInt8) -> Double {
    let n = Int(value)
    if n < 100 { return Double(n + 1) / 20 }
    if n < 120 { return 5 + Double(n - 99) / 10 }
    return min(10, 7 + Double(n - 119) * 0.5)
}

func gsPreDelay(_ value: UInt8) -> Int {
    let v = Int(value)
    switch v {
    case ...50: return v
    case ...60: return 50 + 5 * (v - 50)
    case ...100: return 100 + 10 * (v - 60)
    default: return min(1000, 500 + 20 * (v - 100))
    }
}

func gsFeedback(_ value: UInt8) -> Double {
    Double(min(49, max(-49, Int(value) - 64))) * 0.02
}

// Return delay in frames. The two long ranges trade resolution at
// 550 ms (table 2) and 600 ms (table 3) for longer feedback taps.
func gsLongDelay(_ value: UInt8, _ rate: Double, continuous: Bool = false) -> Double {
    let n = Int(value), change = continuous ? 80 : 70
    let ms = min(1000, 200 + 5 * (n + max(0, n - change)))
    return Double(ms) * rate / 1000
}

// Table 4 has 0.1, 0.5, 1, 10 and 20 ms regions.
func gsDelay(_ value: UInt8, _ rate: Double) -> Double {
    let n = Int(value)
    if n <= 90 { return Double(gsPreDelay(value)) * rate / 10_000 }
    if n <= 116 { return Double(40 + (n - 90) * 10) * rate / 1000 }
    return Double(min(500, 300 + (n - 116) * 20)) * rate / 1000
}

func gsDamping(_ value: UInt8, _ gs: GSCurves) -> Double {
    if value >= 120 { return 1 }
    let g = gs.cutoff(value + 8)
    return 2 * g / (1 + 2 * g)
}

// Keep the recirculating signal linear through full scale. At very short
// delay times repeated passes at 98% feedback can otherwise add up to 50x
// the input. Above full scale, bend the return smoothly toward 1.25. Apply
// the same gain to both sides, leaving the dry signal and first tap alone.
@inline(__always)
private func gsLoopGain(_ peak: Double) -> Double {
    if peak <= 1 { return 1 }
    let x = peak - 1
    return (1 + x / sqrt(1 + 16 * x * x)) / peak
}

@inline(__always)
func gsLoopReturn(_ x: SIMD2<Double>) -> SIMD2<Double> {
    x * gsLoopGain(max(abs(x.x), abs(x.y)))
}

@inline(__always)
func gsLoopReturn(_ x: Double) -> Double { x * gsLoopGain(abs(x)) }
