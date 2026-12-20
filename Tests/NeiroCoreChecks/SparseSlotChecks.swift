// SPDX-License-Identifier: MIT

// Compare the fast scan with all physical slots. In particular an
// exclusive class takes the last hole, even when a high slot was freed.
enum SparseSlotChecks {
    static func run(_ piano: Tone, _ storage: Storage) {
        var layer = piano.pointee.regions[0]
        layer.gen[.exclusiveClass] = 1
        let layers = try! storage.copy([layer])
        let hat = Tone(try! storage.make(1) {
            Preset(bank: 128, program: 0, name: piano.pointee.name, regions: layers)
        })
        let ch = Channel()
        var random: UInt64 = 0x335515
        func draw(_ bound: Int) -> Int {
            random = random &* 6364136223846793005 &+ 1442695040888963407
            return Int(random >> 32) % bound
        }
        var checks = 0
        for n in [1, 2, 3, 4, 7, 8, 16, 63, 64, 65, 127, 256, 1023, 1024] {
            var pool = try! VoicePool(n, storage: storage)
            let slots = pool.slots
            func verify(_ order: VoiceSlots, _ limit: Int) {
                var pos = 0
                for i in order {
                    precondition(i >= pos && i < n)
                    while pos < i {
                        precondition(slots[pos].region == nil, "Skipped a live slot")
                        pos += 1
                    }
                    pos += 1
                }
                while pos < n {
                    precondition(slots[pos].region == nil, "Skipped a high slot")
                    pos += 1
                }
                let last = slots.indices.last(where: { slots[$0].region != nil })
                precondition(limit == (last ?? -1) + 1)
                checks += 1
            }
            func play(_ exclusive: Bool, _ part: Int, _ serial: UInt64, _ pool: inout VoicePool) {
                let tone = exclusive ? hat : piano
                var empty: Int?, victim: Int?
                var rank = (2, UInt64.max, Int.max)
                var stopped: [Int] = []
                for i in slots.indices {
                    let v = slots[i]
                    if v.region == nil {
                        if empty == nil || exclusive { empty = i }
                        continue
                    }
                    let choke = exclusive && v.preset == tone && v.channel == part
                    if choke { stopped.append(i) }
                    let score = ((choke || v.releasing) ? 0 : 1, v.note, i)
                    if score < rank { rank = score; victim = i }
                }
                let target = empty ?? victim!
                pool.trackAdditions()
                precondition(Array(pool.additions).isEmpty)
                pool.trigger(ch, tone, part, 69, 69, 110, serial, 48_000)
                precondition(Array(pool.additions) == [target])
                precondition(slots[target].region != nil && slots[target].note == serial, "Wrong free slot or victim")
                for i in stopped where i != target {
                    precondition(!slots[i].pressed && !slots[i].sostenuto && slots[i].releasing)
                }
                verify(pool.indices, pool.limit)
            }

            play(true, 9, 1, &pool)
            precondition(Array(pool.indices) == [n - 1])
            if n > 1 {
                play(false, 0, 2, &pool)
                precondition(Array(pool.indices) == [0, n - 1])
            }
            // Make the two ranges meet, then open holes at both ends and
            // in the middle. Alternate full-pool steals and sparse refills.
            for step in 0..<(3 * n + 250) {
                if step > n && step.isMultiple(of: 5) {
                    slots[draw(n)].region = nil
                    if step.isMultiple(of: 25) {
                        for i in slots.indices where draw(5) == 0 { slots[i].region = nil }
                    }
                    if step.isMultiple(of: 155) {
                        for i in slots.indices { slots[i].region = nil }
                    }
                    pool.trim()
                    verify(pool.indices, pool.limit)
                }
                play(draw(3) == 0, draw(4), UInt64(step + 3), &pool)
            }
            for i in slots.indices { slots[i].region = nil }
            pool.trim()
            precondition(pool.limit == 0 && Array(pool.indices).isEmpty)
        }
        print("Verified \(checks) slot ranges, exclusive-class chokes and allocation decisions")
    }
}
