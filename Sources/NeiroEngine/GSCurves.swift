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
