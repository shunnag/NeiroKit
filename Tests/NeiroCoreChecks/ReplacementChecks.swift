// SPDX-License-Identifier: MIT
// Compare every saturated attack against a fresh scan, including after
// changes that can promote or retire the winner in a different block.
enum ReplacementChecks {
    // Several voices can share a note serial. Keep their order across
    // block boundaries, even when a different block wins the next search.
    private static func ties(_ storage: Storage) {
        let slots = try! VoicePool(513, storage: storage).slots
        var index = try! ReplacementIndex(slots.count, storage)
        for i in slots.indices {
            slots[i].note = 100
            slots[i].volume.stage = .sustain
        }
        let equal = [15, 16, 127, 128, 255, 256, 383, 384, 511, 512]
        for i in equal { slots[i].note = 1 }
        for i in equal {
            precondition(index.oldest(slots) == i)
            slots[i].note = 101
        }
        precondition(index.oldest(slots) == 0)
        for i in [512, 128, 16] {
            slots[i].volume.stage = .release
            index.invalidate(i)
            precondition(index.oldest(slots) == i)
        }
        slots[16].volume.stage = .sustain
        precondition(index.oldest(slots) == 128)
        slots[0].note = 0
        slots[0].volume.stage = .release
        index.clear()
        precondition(index.oldest(slots) == 0)
    }

    // Compare every lane with the scalar rule, especially when 256 or
    // more voices on one part cannot fit in a byte. Test lane limits
    // independently of the aggregate MIDI reservation limit.
    private static func scores() {
        for ports in 0..<4 {
            var reserve = VoiceReserve()
            for port in 0..<2 where ports & (1 << port) != 0 {
                reserve.reset(Profile.sc55, 16 * port, 16 * port + 16)
            }
            var population = VoicePopulation()
            for minimum in 0...64 {
                for i in 0..<32 { reserve.limits[i] = UInt8((minimum + 7 * i) % 65) }
                for n in [0, 1, 2, 63, 64, 65, 127, 255, 256, 257, 512, 1023, 1024] {
                    for i in 0..<32 {
                        population.counts[i] = i.isMultiple(of: 2) ? UInt16(n) : UInt16(reserve.limits[i])
                    }
                    for incoming in 0..<32 {
                        population.counts[incoming] = UInt16(reserve.limits[incoming])
                        let vector = reserve.priorities(incoming, population)
                        for i in 0..<32 {
                            let count = Int(population.counts[i])
                            let limit = Int(reserve.limits[i])
                            let surplus = count > limit || (i == incoming && count == limit && count > 0)
                            let part = i % 16
                            let rank = part == 9 ? 0 : (part < 9 ? part + 1 : part)
                            let ordered = ports & (1 << (i / 16)) != 0
                            precondition(vector[i] == (surplus ? 32 : 0) + (ordered ? rank : 0))
                        }
                        population.counts[incoming] = UInt16(n)
                    }
                }
            }
        }
    }

    static func run(_ tone: Tone, _ storage: Storage) {
        scores()
        ties(storage)
        let ch = Channel()
        var attacks = 0, edited = 0, moved = 0
        let sizes = [1, 15, 16, 17, 31, 32, 33, 47, 63, 64, 65, 79, 80, 81,
                     127, 128, 129, 255, 256, 257, 383, 384, 385, 511, 512, 513,
                     639, 640, 641, 767, 768, 769, 895, 896, 897, 1023, 1024]
        for n in sizes {
            var pool = try! VoicePool(n, storage: storage)
            let slots = pool.slots
            let rate = n.isMultiple(of: 2) ? 48_000.0 : 96_000.0
            for i in slots.indices {
                let part = (i / 7) % 32, key = 36 + i % 64
                pool.trigger(ch, tone, part, key, key, 91, UInt64(1 + i / 3), rate)
                precondition(slots[i].region != nil)
            }
            for j in 0..<768 {
                let index = (j &* 71 &+ 39) % n
                let part = slots[index].channel
                let key = slots[index].key
                let next = UInt64(n + j * 2 + 1)
                switch j % 53 {
                case 2, 10:
                    pool.matching(part, key) { v in
                        v.pointee.off(ch, rate)
                        edited += 1
                    }
                case 19:
                    pool.forPart(part) { v in
                        v.pointee.volume.finish(96)
                        edited += 1
                    }
                case 25:
                    let target = 36 + (key + j + 7) % 64
                    if pool.connect(ch, tone, part, from: key, to: target, sampleKey: target,
                                    velocity: 115, serial: next, time: 0, rate: rate) { moved += 1 }
                case 30:
                    slots[index].region = nil
                    pool.trim()
                case 35: pool.reserve.reset(j.isMultiple(of: 2) ? Profile.sc55 : Profile.xg, 0, 32)
                case 47: pool.reserve.reset(Profile.gm, 0, 32)
                default: break
                }

                let incoming = (j * 19 + j / 71) % 32
                let chosen: Int
                if let hole = slots.indices.first(where: { slots[$0].region == nil }) {
                    chosen = hole
                } else if pool.reserve.active && slots.contains(where: { $0.channel != incoming }) {
                    var census = VoicePopulation()
                    census.collect(slots)
                    chosen = pool.reserve.replacement(slots, incoming, next + 1, census)
                } else {
                    chosen = slots.indices.min {
                        (slots[$0].releasing ? 0 : 1, slots[$0].note, $0) <
                        (slots[$1].releasing ? 0 : 1, slots[$1].note, $1)
                    }!
                }
                let pitch = 36 + j % 64
                pool.trigger(ch, tone, incoming, pitch, pitch, 115, next + 1, rate)
                let actual = slots.indices.first { slots[$0].region != nil && slots[$0].note == next + 1 }
                precondition((actual ?? -1) == chosen, "voice limit \(n), attack \(j)")
                attacks += 1
            }
        }
        precondition(moved > 0 && edited > 0)
        print("Verified \(attacks) replacements after \(edited) release edits and \(moved) pitch transfers")
    }
}
