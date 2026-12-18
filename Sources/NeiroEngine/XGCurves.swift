// SPDX-License-Identifier: MIT
import Darwin

// Shared by every slot on one module. Compute the bilinear transforms and
// dynamics time constants only while opening the instrument, including
// for controller-driven filter sweeps.
struct XGCurves {
    let sweep: UnsafeBufferPointer<SIMD2<Double>>
    let attack, release: UnsafeBufferPointer<Double>
    let peakDecay: Double

    init(_ rate: Double, _ storage: Storage) throws {
        let corners = try storage.buffer(repeating: SIMD2<Double>.zero, count: 128)
        for i in 0..<128 {
            let x = Double(i) / 127
            corners[i].x = tan(Double.pi * min(0.4, 70 * exp2(6 * x) / rate))
            corners[i].y = tan(Double.pi * min(0.4, 95 * exp2(5.5 * x) / rate))
        }
        sweep = .init(corners)
        let a: [Double] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 16, 18, 20, 23, 26, 30, 35, 40]
        let r: [Double] = [10, 15, 25, 35, 45, 55, 65, 75, 85, 100, 115, 140, 170, 230, 340, 680]
        attack = try storage.copy(a.map { 1 - exp(-1000 / (rate * $0)) })
        release = try storage.copy(r.map { 1 - exp(-1000 / (rate * $0)) })
        peakDecay = exp(-1 / (rate * 0.012))
    }
}
