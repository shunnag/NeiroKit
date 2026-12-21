// SPDX-License-Identifier: MIT
// Compare every saturated attack against a fresh scan, including after
// changes that can promote or retire the winner in a different block.
enum ReplacementChecks {
    static func run(_ tone: Tone, _ storage: Storage) {
        let ch = Channel()
        var attacks = 0, edited = 0, moved = 0
        for n in [1, 15, 16, 17, 31, 32, 33, 47, 63, 64, 65, 79, 80, 81, 127, 128, 129, 257, 511, 1023, 1024] {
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
