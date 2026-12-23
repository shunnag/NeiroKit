// SPDX-License-Identifier: MIT
#if arch(arm64)
// Exercise both fixed-pitch paths with the same cases that are compared
// against single-sample rendering. Never assume MIDI key equality implies
// that two voices can share their resampled input.
struct PairWindowChecks {
    private let windows: UnsafeMutablePointer<PairWindows>
    private let expected, actual: GuardedPair
    private let alternate: UnsafeMutablePointer<Region>
    private let pcm: UnsafeMutablePointer<Float>
    private var reused = 0, rejected = 0

    init(_ storage: Storage, _ first: Region) throws {
        windows = try storage.make(1) { try PairWindows(storage) }
        expected = try GuardedPair(storage, width: 66)
        actual = try GuardedPair(storage, width: 66)
        alternate = try storage.make(1) { first }
        pcm = try storage.buffer(repeating: 0 as Float, count: 2048).baseAddress!
        for i in 0..<2048 { pcm[i] = Float((i * 719 % 991) - 495) / 501 }
    }

    private func compare(_ x: Voice, _ y: Voice) {
        precondition(x.age == y.age && x.position == y.position && x.stride == y.stride)
        precondition(x.volume.level.bitPattern == y.volume.level.bitPattern && x.volume.remaining == y.volume.remaining)
        precondition(x.modulation.level == y.modulation.level && x.modulation.remaining == y.modulation.remaining)
        precondition(x.envelopeHeld == y.envelopeHeld && x.steady == y.steady)
        precondition(x.controlCutoff == y.controlCutoff && x.filter.bypass == y.filter.bypass)
        for (a,b) in [(x.filter.a1, y.filter.a1), (x.filter.a2, y.filter.a2), (x.filter.b0, y.filter.b0),
                      (x.filter.x1, y.filter.x1), (x.filter.x2, y.filter.x2),
                      (x.filter.y1, y.filter.y1), (x.filter.y2, y.filter.y2)] {
            precondition(a.bitPattern == b.bitPattern)
        }
    }

    mutating func trial(_ first: Voice, _ second: Voice, frames: Int, movingAt rate: Double?, index: Int) {
        func run(_ a: inout Voice, _ b: inout Voice, _ out: GuardedPair, _ cache: UnsafeMutablePointer<PairWindows>?) -> Bool {
            out.reset()
            if let rate { return Voice.movingPair(&a, &b, out.left, out.right, frames, rate, cache) }
            return Voice.pair(&a, &b, out.left, out.right, frames, cache)
        }
        func check(_ a: Voice, _ b: Voice) -> Bool {
            var x = a, y = b, u = a, v = b
            let ok = run(&x, &y, expected, nil)
            precondition(run(&u, &v, actual, windows) == ok)
            compare(x, u)
            compare(y, v)
            expected.check(frames, trial: index, depth: 0)
            actual.check(frames, trial: index, depth: 0)
            for i in 0..<frames {
                precondition(expected.left[i].bitPattern == actual.left[i].bitPattern &&
                             expected.right[i].bitPattern == actual.right[i].bitPattern,
                             "Shared interpolation trial \(index) at frame \(i)")
            }
            return ok
        }
        func hit(_ a: Voice, _ b: Voice) -> Bool {
            windows.pointee.window(a, b, a.region!.pointee.pcm!, b.region!.pointee.pcm!)?.hit == true
        }
        windows.pointee.beginBlock()
        guard check(first, second) else {
            // This includes moving filters that switch to bypass after
            // the first tick. No partial result can survive a fallback.
            precondition(!hit(first, second))
            rejected += 1
            return
        }
        precondition(hit(first, second))
        var a = first, b = second
        // A hit still has to apply independent gain, amplitude and history.
        a.gain *= 0.23
        b.volume.level *= 0.75
        a.filter.x1 += 0.125
        b.filter.y2 -= 0.25
        precondition(check(a, b))
        reused += 2 * frames
        // A collision in the same slot must leave an exact result. Change
        // each metadata field in isolation, alternating the affected lane.
        func change(_ v: inout Voice) {
            switch (index >> 1) & 3 {
            case 0: v.position += 1.0 / 512
            case 1: v.stride += 1.0 / 64
            case 2:
                let original = v.resampler
                v.resampler.setStride(2.5)
                if original.sharesBand(with: v.resampler) { v.resampler.setStride(1) }
            default:
                alternate.pointee = v.region!.pointee
                precondition(alternate.pointee.length <= 2048)
                alternate.pointee.pcm = UnsafePointer(pcm)
                v.region = UnsafePointer(alternate)
            }
        }
        if index & 1 == 0 { change(&a) } else { change(&b) }
        _ = check(a, b)
        precondition(!hit(a, b) && hit(first, second))
        precondition(check(first, second))
        windows.pointee.beginBlock()
        precondition(!hit(first, second))
    }

    func verify() {
        func enabled(_ front: Int, _ back: Int) -> Bool {
            let slots = VoiceSlots(lower: front, upper: 1024 - back, limit: back == 0 ? front : 1024)
            return PairWindows.isDense(slots)
        }
        let n = PairWindows.threshold
        precondition(!enabled(0, 1) && !enabled(32, 1))
        precondition(!enabled(n - 2, 1) && !enabled(n - 1, 0))
        precondition(enabled(n - 1, 1) && enabled(n, 0) && enabled(0, n))
        precondition(enabled(1000, 24))
        precondition(reused > 8_000 && rejected > 10)
        print("Verified \(reused) samples from repeated pairs and \(rejected) fallbacks")
    }
}
#endif
