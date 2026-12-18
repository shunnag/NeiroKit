// SPDX-License-Identifier: MIT
import Darwin

struct Phase {
    var position: UInt64 = 0, increment: UInt64 = 0
    static let cycle = 18446744073709551616.0

    mutating func set(_ hz: Double, _ rate: Double) {
        increment = UInt64((Self.cycle * (hz / rate)).rounded())
    }

    static func offset(_ degrees: Int) -> UInt64 {
        UInt64(Self.cycle * (Double((degrees + 360) % 360) / 360))
    }

    @inline(__always)
    func pair(_ shift: UInt64) -> SIMD2<Double> {
        #if arch(arm64)
        // Fold both channels and evaluate the same polynomial in two
        // NEON lanes. Form offsets in the integer phase domain so that
        // quadrature and a skipped block retain identical samples.
        typealias V = SIMD2<Double>
        let f = V(Double(Int64(bitPattern: position)),
                  Double(Int64(bitPattern: position &+ shift))) / (0.5 * Self.cycle)
        var t = f.replacing(with: -1 - f, where: f .< -0.5)
        t = t.replacing(with: 1 - f, where: f .> 0.5)
        let x = Double.pi * t
        let z = x * x
        var y = V(repeating: 1.0 / 362880).plusProduct(z, V(repeating: -1.0 / 39916800))
        y = V(repeating: -1.0 / 5040).plusProduct(z, y)
        y = V(repeating: 1.0 / 120).plusProduct(z, y)
        y = V(repeating: -1.0 / 6).plusProduct(z, y)
        return x * V(repeating: 1).plusProduct(z, y)
        #else
        return SIMD2(sine(), sine(shift))
        #endif
    }

    @inline(__always)
    func sine(_ shift: UInt64 = 0) -> Double {
        // Fold onto [-pi/2, pi/2]. A bounded polynomial avoids a library
        // range reduction and leaves no cumulative error in the oscillator.
        let f = Double(Int64(bitPattern: position &+ shift)) / (0.5 * Self.cycle)
        let x = Double.pi * (f < -0.5 ? -1 - f : (f > 0.5 ? 1 - f : f))
        let z = x * x
        var y = (1.0 / 362880).addingProduct(z, -1.0 / 39916800)
        y = (-1.0 / 5040).addingProduct(z, y)
        y = (1.0 / 120).addingProduct(z, y)
        y = (-1.0 / 6).addingProduct(z, y)
        return x * 1.0.addingProduct(z, y)
    }
}
