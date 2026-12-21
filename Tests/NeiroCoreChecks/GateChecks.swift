// SPDX-License-Identifier: MIT

// Drive the finite response in groups and in single-frame calls. The two
// paths must agree on the return buses and when the last tail retires.
enum GateChecks {
    static func run() {
        var checked = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000, 384_000] {
            let storage = Storage()
            defer { withExtendedLifetime(storage) {} }
            let curves = try! XGCurves(rate, storage)
            let corners = try! FilterCorners(rate: rate, storage: storage)
            let users = try! GSUserEffects(storage)
            var block = try! Mix(storage: storage)
            var single = try! Mix(storage: storage)
            let size = Int(0.715 * rate) + 2
            func make() -> GSInsertion {
                let history = try! storage.buffer(repeating: SIMD2<Float>(17, -23), count: size)
                return try! GSInsertion(rate: rate, history: history, corners: corners,
                                        curves: curves, storage: storage)
            }
            var grouped = make(), reference = make()
            func edit(_ address: Int, _ value: UInt8) {
                var byte = value
                withUnsafePointer(to: &byte) {
                    let data = Payload(bytes: $0, count: 1)
                    grouped.receive(address, data, dual: false, users: users)
                    reference.receive(address, data, dual: false, users: users)
                }
            }
            let bands = SIMD4<UInt8>(0, 64, 0, 64)
            var step = 0
            func render(_ frames: Int, silent: Bool = false) {
                var offset = 0
                while offset < frames {
                    // Visit every block size, including unaligned groups.
                    let n = min(frames - offset, 1 + (step * 17) % Mix.blockSize)
                    let eq = step % 3 == 0
                    step += 1
                    block.clear(equalize: true)
                    for i in 0..<n {
                        let t = checked + i
                        if silent || t % 43 < 7 { continue }
                        block.insertL[i] = Float(t * 157 % 311 - 155) / 159
                        block.insertR[i] = Float(t * 353 % 733 - 366) / 369
                    }
                    grouped.process(block, n, equalize: eq, bands: bands)
                    for i in 0..<n {
                        single.clear(equalize: true)
                        single.insertL[0] = block.insertL[i]
                        single.insertR[0] = block.insertR[i]
                        reference.process(single, 1, equalize: eq, bands: bands)
                        func check(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>) {
                            precondition(a[i].isFinite && a[i].bitPattern == b[0].bitPattern)
                        }
                        check(block.left, single.left)
                        check(block.right, single.right)
                        check(block.eqL, single.eqL)
                        check(block.eqR, single.eqR)
                        check(block.room, single.room)
                        check(block.chorus, single.chorus)
                        check(block.delay, single.delay)
                    }
                    precondition(grouped.hasTail == reference.hasTail)
                    checked += n
                    offset += n
                }
            }
            var patch = GSInsertionSettings()
            patch.select(GSInsertionSettings.gate, GSProgram(GSInsertionSettings.gate))
            patch.parameters[0x18] = 91
            patch.parameters[0x19] = 65
            for shape: UInt8 in 0...3 {
                patch.parameters[3] = shape
                patch.parameters[4] = shape == 0 ? 127 : 0
                patch.parameters[5] = shape == 0 ? 99 : 0
                grouped.restore(patch)
                reference.restore(patch)
                render(37, silent: true)
                render(shape == 0 ? size + 521 : 4_143)
                edit(3, (shape + 1) % 4)
                edit(4, 1)
                edit(5, 4)
                edit(0x13, 76)
                edit(0x14, 52)
                render(shape == 0 ? size + 291 : 2_317)
                render(Int(rate * 0.14), silent: true)
                precondition(!grouped.hasTail)
                render(2_019)
                precondition(grouped.hasTail)
            }
        }
        print("Verified \(checked) Gate Reverb frames with seven return buses")
    }
}
