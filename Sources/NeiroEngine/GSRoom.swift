// SPDX-License-Identifier: MIT
import Darwin

// GS insertion reverb. A stereo pre-delay excites a four-line lossless
// scattering network. Attenuation is computed for each line's own length
// so changing the room size does not accidentally change decay time.
struct GSRoom {
    typealias Pair = SIMD2<Double>
    private let rate: Double
    private var early, a, b: GSLine
    private var pre = 0.0, wet = 0.0, reflection = 0.0, damp = 1.0
    private var delays = SIMD4<Double>.zero, loss = SIMD4<Double>.zero
    private var low = SIMD4<Double>.zero

    init(_ rate: Double, _ history: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        self.rate = rate
        let n = history.count / 3
        early = GSLine(.init(rebasing: history[0..<n]))
        a = GSLine(.init(rebasing: history[n..<(2 * n)]))
        b = GSLine(.init(rebasing: history[(2 * n)...]))
    }

    mutating func clear() {
        early.clear()
        a.clear()
        b.clear()
        low = .zero
    }

    var drained: Bool { early.drained && a.drained && b.drained && (low * low).max() < 1e-40 }

    mutating func configure(_ p: SIMD32<UInt8>, _ gs: GSCurves) {
        let kind = Int(p[3])
        let size = SIMD8<Double>(0.51, 0.69, 0.95, 0.87, 1.29, 1.49, 1, 1)[kind]
        let time = SIMD8<Double>(0.8, 1, 1.9, 1.6, 3.2, 4.5, 1, 1)[kind]
        let decay = 0.12 + time * exp2((Double(p[5]) - 120) / 24)
        reflection = SIMD8<Double>(0.41,0.28,0.18,0.55,0.29,0.22,0,0)[kind]
        pre = Double(gsPreDelay(p[4])) * rate / 10000
        early.setSpan(pre)
        wet = Double(p[0x12]) / 127
        damp = gsDamping(p[6], gs)
        delays = SIMD4(0.0127,0.0179,0.0233,0.0301) * (size * rate)
        for i in 0..<4 {
            delays[i] = max(1, delays[i].rounded())
            loss[i] = exp2(-9.965784284662087 * delays[i] / (rate * decay))
        }
        a.setSpan(max(delays.x, delays.y))
        b.setSpan(max(delays.z, delays.w))
    }

    mutating func process(_ x: Pair) -> Pair {
        early.push(x)
        let input = early.pair(Pair(repeating: pre))
        early.step()
        let y = SIMD4(a.tap(delays.x,0), a.tap(delays.y,1), b.tap(delays.z,0), b.tap(delays.w,1))
        low += (y - low) * damp
        let v = low * loss
        let s = Pair(v.x + v.y, v.x - v.y)
        let t = Pair(v.z + v.w, v.z - v.w)
        a.push((s + t) * 0.5 + input * 0.35)
        b.push((s - t) * 0.5 + Pair(-input.y, input.x) * 0.35)
        a.step()
        b.step()
        let diffuse = Pair(y.x + y.w, y.y - y.z) * 0.33
        return x * (1 - wet) + (input * reflection + diffuse) * wet
    }
}
