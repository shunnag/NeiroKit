// SPDX-License-Identifier: MIT

// Compare the fast scan with all physical slots. In particular an
// exclusive class takes the last hole, even when a high slot was freed.
enum SparseSlotChecks {
    // Check the final state of every layer independently of the indexes.
    // A single strike may occupy both ends of the pool, including several
    // members of the same exclusive class. New layers must survive together.
    private static func layered(_ piano: Tone, _ storage: Storage) {
        let channel = Channel()
        func preset(_ groups: [Float]) -> Tone {
            let zones = groups.map { group in
                var layer = piano.pointee.regions[0]
                layer.gen[.exclusiveClass] = group
                return layer
            }
            let regions = try! storage.copy(zones)
            return Tone(try! storage.make(1) {
                Preset(bank: 128, program: 0, name: piano.pointee.name, regions: regions)
            })
        }
        let tones = [preset([1, 0, 1, 2]), preset([1, 2]), preset([0, 1, 1]), preset([1])]
        var checked = 0
        for capacity in [1, 2, 3, 4, 7, 16, 24, 63, 64, 65, 129, 256, 1024] {
            var pool = try! VoicePool(capacity, storage: storage)
            let expected = try! VoicePool(capacity, storage: storage).slots
            let slots = pool.slots
            for step in 0..<(2 * capacity + 256) {
                let part = step % 7 < 3 ? 9 : (step * 13 + step / 19) % 32
                let tone = tones[(step + step / 5) % tones.count]
                let serial = UInt64(step + 1)
                if step.isMultiple(of: 53) {
                    let mode = [Profile.gm, Profile.sc55, Profile.xg][step / 53 % 3]
                    pool.reserve.reset(mode, 0, 32)
                }
                if step % 31 == 11 {
                    // Fill the same holes again without rendering in between.
                    for i in slots.indices where i == 0 || i == capacity - 1 || i % 11 == step % 11 {
                        slots[i].region = nil
                        expected[i].region = nil
                    }
                    pool.trim()
                }
                for j in tone.pointee.regions.indices {
                    let zone = tone.pointee.regions.baseAddress! + j
                    let group = zone.pointee.gen[.exclusiveClass]
                    if group != 0 {
                        for i in expected.indices where expected[i].channel == part &&
                            expected[i].note != serial && expected[i].preset == tone &&
                            expected[i].region?.pointee.gen[.exclusiveClass] == group {
                            expected[i].pressed = false
                            expected[i].sostenuto = false
                            expected[i].volume.finish(240)
                        }
                    }
                    let holes = expected.indices.filter { expected[$0].region == nil }
                    let target: Int
                    if let hole = group == 0 ? holes.first : holes.last {
                        target = hole
                    } else if pool.reserve.active && expected.contains(where: { $0.channel != part }) {
                        // Use the separately checked reservation policy with
                        // a fresh population count for every new layer.
                        var population = VoicePopulation()
                        population.collect(expected)
                        target = pool.reserve.replacement(expected, part, serial, population)
                    } else {
                        target = expected.indices.min {
                            (expected[$0].releasing ? 0 : 1, expected[$0].note, $0) <
                            (expected[$1].releasing ? 0 : 1, expected[$1].note, $1)
                        }!
                    }
                    if target < 0 || (expected[target].region != nil && expected[target].note == serial) { break }
                    expected[target].start(channel, tone: tone, layer: zone, part: part, key: 69, sampleKey: 69,
                                           velocity: 110, serial: serial, rate: 48_000)
                }
                pool.trigger(channel, tone, part, 69, 69, 110, serial, 48_000)
                for i in slots.indices {
                    precondition(slots[i].region == expected[i].region, "Unexpected layer or vacant slot")
                    if expected[i].region == nil { continue }
                    precondition(slots[i].channel == expected[i].channel && slots[i].note == expected[i].note)
                    precondition(slots[i].releasing == expected[i].releasing && slots[i].pressed == expected[i].pressed)
                }
                checked += 1
            }
        }
        print("Verified \(checked) layered strikes, exclusive classes and voice reservations")
    }


    static func run(_ piano: Tone, _ storage: Storage) {
        layered(piano, storage)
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
                var sounding = order
                for i in slots.indices where slots[i].region != nil {
                    precondition(sounding.nextSounding(in: slots) == i, "Reordered a sounding layer")
                }
                precondition(sounding.nextSounding(in: slots) == nil)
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
                let expected = slots.indices.filter { slots[$0].region != nil && slots[$0].channel == part }
                var visited = [Int]()
                pool.forPart(part) { visited.append(slots.baseAddress!.distance(to: $0)) }
                precondition(visited == expected, "Part selection missed a disjoint slot")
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
