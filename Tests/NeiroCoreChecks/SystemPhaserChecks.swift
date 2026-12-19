// SPDX-License-Identifier: MIT
// In the system slot the mono and two-channel entry points should agree,
// including their history after a live edit or a silent gap.
enum SystemPhaserChecks {
    // With the sweep disabled this is a cascade of fixed first-order
    // all-passes. Keep the previous input and output of each stage so
    // this reference does not depend on the engine's packed delay state.
    static func impulse(_ rate: Double, _ curves: XGCurves, _ storage: Storage) -> Int {
        let history = try! storage.buffer(repeating: SIMD2<Float>.zero, count: Int(0.12 * rate) + 2)
        var motion = try! XGMotion(rate, curves, history, storage)
        var checked = 0
        for stereo in [false, true] {
            for variation in [false, true] {
                for stages in stereo ? 3...6 : 4...12 {
                    for gain in [1, 64, 127] {
                        var p = XGProgram()
                        p.select(0x48, stereo ? 8 : 0)
                        p.edit(2, 0)
                        p.edit(4, gain)
                        p.edit(11, stages)
                        motion.clear(restart: true)
                        motion.configure(p, variation: variation)

                        let n = variation ? stages : min(stages, 6)
                        let k = curves.sweep[p[3]].x
                        let a = (1 - k) / (1 + k)
                        let feedback = Double(gain - 64) / 68
                        var prev = [Double](repeating: 0, count: 2 * (n + 1))
                        for i in 0..<513 {
                            let sample = SIMD2<Double>(i == 0 ? 1 : 0, i == 28 ? -0.5 : 0)
                            let actual = motion.process(sample, type: 0x48, attack: nil)
                            for ch in 0..<2 {
                                let first = ch * (n + 1)
                                var x = stereo ? sample[ch] : (sample.x + sample.y) * 0.5
                                x += feedback * prev[first + n]
                                for j in first..<(first + n) {
                                    let y = prev[j] + a * (prev[j + 1] - x)
                                    prev[j] = x
                                    x = y
                                }
                                prev[first + n] = x
                                precondition(abs(actual[ch] - x) < 1e-11)
                                checked += 1
                            }
                        }
                    }
                }
            }
        }
        return checked
    }

    static func run() {
        var checks = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000, 384_000] {
            let storage = Storage()
            defer { withExtendedLifetime(storage) {} }
            let curves = try! XGCurves(rate, storage)
            checks += impulse(rate, curves, storage)
            let corners = try! FilterCorners(rate: rate, storage: storage)
            func makeProcessor() -> XGProcessor {
                let history = try! storage.buffer(repeating: SIMD2<Float>.zero, count: Int(0.12 * rate) + 2)
                let motion = try! XGMotion(rate, curves, history, storage)
                let space = try! XGSpace(rate, history, storage)
                return XGProcessor(rate, corners, motion, space, variation: false)
            }
            var fast = makeProcessor()
            var full = makeProcessor()
            var patch = XGSystemPrograms.program(0x48, 0, room: false)
            func set(_ fresh: Bool = false) {
                fast.configure(patch, preserving: !fresh)
                full.configure(patch, preserving: !fresh)
            }
            func compare(_ n: Int, silence: Bool = false) {
                for i in 0..<n {
                    let signal = silence || i % 53 < 7 ? Float.zero : Float(i * 967 % 997 - 498) / 503
                    let left = fast.systemChorus(signal)
                    let right = full.step(.init(repeating: signal), variation: false, system: true)
                    precondition(left.x.isFinite && left.y.isFinite)
                    precondition(left.x.bitPattern == right.x.bitPattern && left.y.bitPattern == right.y.bitPattern)
                    precondition(fast.hasTail == full.hasTail)
                    checks += 1
                }
            }
            set(true)
            compare(4096)
            for n in [4, 5, 6, 7, 12] {
                for shift in 0...1 {
                    patch.edit(11, n)
                    patch.edit(12, shift)
                    patch.edit(4, shift == 0 ? 1 : 127)
                    patch.edit(1, shift == 0 ? 0 : 127)
                    patch.edit(2, n == 5 ? 0 : 127)
                    set()
                    compare(1723)
                    fast.skip(2339)
                    full.skip(2339)
                    compare(1011)
                    patch.edit(7, 71)
                    patch.edit(9, 59)
                    set()
                    compare(1667)
                    patch.edit(7, 64)
                    patch.edit(9, 64)
                    set()
                    compare(1873)
                    compare(512, silence: true)
                    fast.clear(restart: false)
                    full.clear(restart: false)
                    compare(65, silence: true)
                    compare(991)
                    set(true)
                }
            }
            patch = XGSystemPrograms.program(0x48, 0, room: false)
            set(true)
            compare(33)
            compare(Int(rate * 6) + 1, silence: true)
            precondition(!fast.hasTail && !full.hasTail)
            compare(513)
        }
        print("Verified \(checks) phaser outputs and tail states")
    }
}
