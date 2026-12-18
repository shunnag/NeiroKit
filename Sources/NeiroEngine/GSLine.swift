// SPDX-License-Identifier: MIT
import Darwin

// A program can partition the existing GS insertion memory into multiple
// simultaneous stages. Clearing changes only indices. Unwritten frames
// always read as zero, including the far sample of a fractional delay.
struct GSLine {
    typealias Pair = SIMD2<Double>
    private let buffer: UnsafeMutableBufferPointer<SIMD2<Float>>
    private var position = 0, filled = 0, remaining = 0, span = 0

    init(_ source: UnsafeMutableBufferPointer<SIMD2<Float>>) {
        buffer = source
    }

    var drained: Bool { remaining == 0 }

    var pitchHistory: PitchHistory {
        PitchHistory(samples: buffer, position: position, available: filled, channel: 0)
    }

    mutating func clear() {
        position = 0
        filled = 0
        remaining = 0
    }

    mutating func setSpan(_ frames: Double) {
        let n = min(buffer.count, Int(frames) + 3)
        if remaining > 0 { remaining = max(1, remaining + n - span) }
        span = n
    }

    @inline(__always)
    mutating func push(_ pair: Pair) {
        if max(abs(pair.x), abs(pair.y)) > 1e-20 {
            buffer[position] = SIMD2<Float>(pair)
            remaining = span
        } else {
            buffer[position] = .zero
            if remaining != 0 { remaining -= 1 }
        }
    }

    @inline(__always)
    func tap(_ offset: Double, _ channel: Int) -> Double {
        let delay = min(Double(buffer.count - 1), max(0, offset))
        let i = Int(delay)
        if i > filled { return 0 }
        let f = delay - Double(i)
        let first = position >= i ? position - i : position + buffer.count - i
        let second = first == 0 ? buffer.count - 1 : first - 1
        let a = Double(buffer[first][channel])
        let b = i == filled ? 0 : Double(buffer[second][channel])
        return a.addingProduct(b - a, f)
    }

    @inline(__always)
    func pair(_ shift: Pair) -> Pair {
        Pair(tap(shift.x, 0), tap(shift.y, 1))
    }

    @inline(__always)
    mutating func step() {
        filled = min(buffer.count - 1, filled + 1)
        position += 1
        if position == buffer.count { position = 0 }
    }
}
