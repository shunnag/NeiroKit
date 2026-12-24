// SPDX-License-Identifier: MIT
#if arch(arm64)
enum MixPairChecks {
    // Compare every bus with two ordered single-voice mixes, including
    // existing samples and the unused suffix of a short block.
    static func run() {
        let storage = Storage(), tables = Tables.shared!
        defer { withExtendedLifetime(storage) {} }
        let size = Mix.blockSize
        let lanes = try! storage.allocate(Float.self, count: 2 * size + 2)
        let samples = lanes + 1
        for i in 0..<(2 * size + 2) {
            lanes[i] = i % 13 == 0 ? -0.0 : Float((i * 773 % 1931) - 951) / 941
        }
        let voices = try! storage.make(2) {
            Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
        }
        let a = voices, b = voices + 1
        var reference = try! Mix(storage: storage)
        var result = try! Mix(storage: storage)
        let n = size * 9
        let seed = try! storage.allocate(Float.self, count: n)
        for i in 0..<n { seed[i] = i % 7 == 0 ? -0.0 : Float((i * 263 % 1117) - 558) / 541 }

        func configure(_ v: UnsafeMutablePointer<Voice>, _ flags: Int, _ k: Int) -> Int {
            v.pointee.left = k % 7 == 0 ? 0 : Float(k % 157) / 157
            v.pointee.right = Float(173 - k % 173) / 173
            v.pointee.dry = [Float(0), 0.273, 1][k % 3]
            v.pointee.reverbSend = flags & 1 == 0 ? 0 : 0.331
            v.pointee.chorusSend = flags & 2 == 0 ? 0 : 0.777
            v.pointee.delaySend = flags & 4 == 0 ? 0 : 0.515
            return Int.bitWidth - flags.leadingZeroBitCount
        }
        var accepted = 0
        for k in 0..<(3 * 64 * size) {
            let count = k % size + 1
            let lastA = configure(a, k / size & 7, k)
            let lastB = configure(b, k / (8 * size) & 7, k * 5 + 1)
            reference.left.update(from: seed, count: n)
            result.left.update(from: seed, count: n)
            reference.sends = k / 7 & 3
            result.sends = reference.sends
            let mixed = result.addPair(a, b, samples, count)
            precondition(mixed == (lastA == lastB))
            if mixed {
                reference.add(a, samples, count, gs: false, equalize: false)
                reference.add(b, samples + size, count, gs: false, equalize: false)
                accepted += 1
            }
            precondition(result.sends == reference.sends)
            for i in 0..<n where reference.left[i].bitPattern != result.left[i].bitPattern {
                fatalError("Pair mix mismatch in trial \(k) at bus \(i / size) frame \(i % size)")
            }
        }
        for i in 0..<(2 * size + 2) {
            let expected: Float = i % 13 == 0 ? -0.0 : Float((i * 773 % 1931) - 951) / 941
            precondition(lanes[i].bitPattern == expected.bitPattern)
        }
        print("Paired mixer output and fallback guards passed (\(accepted) pairs)")
    }
}
#endif
