// SPDX-License-Identifier: MIT
// The scalar system input is also the fallback for short requests.
// Use a second delay ring so a wrong write cannot become its own reference.
enum SystemRoomChecks {
    static func run() {
        var checked = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000, 384_000] {
            let storage = Storage()
            defer { withExtendedLifetime(storage) {} }
            let mix = try! Mix(storage: storage)
            let corners = try! FilterCorners(rate: rate, storage: storage)
            let size = Int(0.45 * rate) + 16
            func room() -> XGSpace {
                let ring = try! storage.buffer(repeating: SIMD2<Float>.zero, count: size)
                return try! XGSpace(rate, ring, storage)
            }
            var single = room(), grouped = room()
            let gain = SIMD2<Float>(0.39, 0.71)
            for (index, msb) in [1, 2, 3, 4, 16, 17, 18, 19].enumerated() {
                var p = XGSystemPrograms.program(msb, 0, room: true)
                precondition(p.room)
                if index != 0 {
                    p.edit(1, 0)
                    p.edit(3, index < 4 ? 0 : 63)
                    p.edit(12, index % 5)
                    p.edit(15, index % 2 == 0 ? 59 : 64)
                }
                single.configure(p, corners, dedicated: false)
                grouped.configure(p, corners, dedicated: false)
                // Cross multiple history wraps, edit a live pre-delay, let
                // the shortest room drain, then start another source.
                let active = 2 * size
                let pause = index == 1 ? Int(2 * rate) : 73
                var frame = 0, block = 0, edited = false, drained = false
                while frame < active + pause + 180 {
                    if !edited && frame >= size {
                        let old = p
                        p.edit(3, p[3] == 0 ? 1 : 0)
                        single.configure(p, corners, dedicated: false, previous: old)
                        grouped.configure(p, corners, dedicated: false, previous: old)
                        edited = true
                    }
                    let n = 1 + ((block * 23 + index) % Mix.blockSize)
                    let chorus = block % 2 == 0
                    for i in 0..<n {
                        let t = frame + i
                        let on = t >= 17 && (t < active || t >= active + pause)
                        mix.room[i] = on ? Float(t * 79 % 251 - 125) / 256 : 0
                        mix.left[i] = i % 3 == 0 ? -0.0 : 0.23
                        mix.right[i] = -0.31
                        mix.insertL[i] = 0.05
                        mix.insertR[i] = -0.01
                    }
                    if n < Mix.blockSize { mix.left[n] = 98 }
                    grouped.applySystem(mix, n, gain, chorus: chorus)
                    if n < Mix.blockSize { precondition(mix.left[n] == 98) }
                    for i in 0..<n {
                        let dry = SIMD2<Float>(i % 3 == 0 ? -0.0 : 0.23, -0.31)
                        let wet = single.system(mix.room[i]) * gain
                        let expected = dry + (chorus ? SIMD2(0.05, -0.01) + wet : wet)
                        precondition(expected.x.bitPattern == mix.left[i].bitPattern)
                        precondition(expected.y.bitPattern == mix.right[i].bitPattern)
                    }
                    precondition(grouped.hasTail == single.hasTail)
                    if frame >= active && !grouped.hasTail { drained = true }
                    frame += n
                    checked += n
                    block += 1
                }
                if index == 1 { precondition(drained && grouped.hasTail) }
            }
        }
        print("Verified \(checked) stereo XG room frames across history wraps, live edits and tails")
    }
}
