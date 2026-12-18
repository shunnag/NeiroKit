// SPDX-License-Identifier: MIT
import Darwin

// First-order antiderivative antialiasing. Integrate each curve between
// adjacent input samples, including crossings of either clipping corner.
// A soft saturator x/sqrt(1+x*x) has primitive sqrt(1+x*x). Rationalizing
// the difference gives the same expression even for equal input samples.
struct DriveCurve {
    private var last = 0.0, root = 1.0

    private func primitive(_ x: Double) -> Double {
        abs(x) <= 1 ? 0.5 * x * x : abs(x) - 0.5
    }

    mutating func sample(_ x: Double, edge: Double) -> Double {
        let next = sqrt(1 + x * x)
        let soft = (last + x) / (root + next)
        let hard: Double
        if abs(x - last) < 1e-8 { hard = ((x + last) * 0.5).clamped(-1, 1) }
        else { hard = (primitive(x) - primitive(last)) / (x - last) }
        last = x
        root = next
        return soft.addingProduct(edge, hard - soft)
    }

    var drained: Bool { last == 0 }
}
