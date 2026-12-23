// SPDX-License-Identifier: MIT
// A one-frame render request can use the fast path. Use the actual scalar
// tick as the oracle, including full generator updates on every message.
enum VoiceChecks {
    // Fill the pool with layers of the same age, then compare every
    // replacement against the original ordering, including holes.
    private static func allocation(_ tone: Tone, _ storage: Storage) {
        var checked = 0
        for capacity in [1, 2, 3, 7, 16, 65, 256, 1024] {
            var pool = try! VoicePool(capacity, storage: storage)
            let slots = pool.slots
            let ch = Channel()
            for phase in 0..<5 {
                for i in slots.indices {
                    slots[i].region = tone.pointee.regions.baseAddress!
                    slots[i].note = UInt64((i * 79 + phase) % capacity / 3)
                    slots[i].volume.stage = switch phase {
                    case 1: .release
                    case 2 where i % 7 == 2: .release
                    case 3 where i % 3 != 0: .done
                    default: .sustain
                    }
                    if phase == 4 && i % 3 == 0 { slots[i].region = nil }
                }
                for slot in slots.indices { pool.include(slot) }
                pool.trim()
                for j in 0..<min(48, 2 * capacity + 1) {
                    let next = slots.indices.first { slots[$0].region == nil } ?? slots.indices.min {
                        let a = slots[$0], b = slots[$1]
                        return (a.releasing ? 0 : 1, a.note, $0) < (b.releasing ? 0 : 1, b.note, $1)
                    }!
                    let serial = UInt64(capacity + j + 1)
                    pool.trigger(ch, tone, 0, 69, 69, 115, serial, 48_000)
                    precondition(slots[next].region != nil && slots[next].note == serial)
                    checked += 1
                }
            }
        }
        print("Verified \(checked) layer allocations with sparse, full and releasing pools")
    }

    // Independent, exhaustive choice over a set of filled pools. Unlike
    // the realtime code this oracle can build temporary arrays, recompute
    // counts from scratch and compare all candidates.
    private static func reservedAllocation(_ tone: Tone, _ storage: Storage) {
        var checked = 0
        for capacity in [1, 2, 3, 7, 16, 24, 32, 48, 64, 128, 256, 1024] {
            let pool = try! VoicePool(capacity, storage: storage)
            let slots = pool.slots
            var seed: UInt64 = 17
            func draw(_ n: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % n
            }
            for profile in [Profile.sc55, Profile.xg] {
                var reserve = VoiceReserve()
                reserve.reset(profile, 0, 32)
                let serial = UInt64(capacity + 1)
                for trial in 0..<48 {
                    if profile == Profile.xg && trial % 8 == 7 {
                        for part in 0..<32 { reserve.setXG(part, 0) }
                        for part in 0..<32 { reserve.setXG(part, draw(8)) }
                    }
                    let channels = [1, 2, 8, 16, 32][trial % 5]
                    let incoming = draw(channels)
                    var counts = Array(repeating: 0, count: 32)
                    for i in slots.indices {
                        let p = i < 2 && trial % 4 == 0 ? incoming : draw(channels)
                        slots[i].region = tone.pointee.regions.baseAddress!
                        slots[i].channel = p
                        slots[i].note = i < 2 && trial % 4 == 0 ? serial : UInt64(draw(capacity) / 2)
                        slots[i].volume.stage = draw(5) == 0 ? .release : .sustain
                        counts[p] += 1
                    }
                    var demand = 0
                    for part in 0..<32 where counts[part] > 0 || part == incoming {
                        demand += Int(reserve.limits[part])
                    }
                    var eligible = [Int]()
                    for i in slots.indices where slots[i].note != serial {
                        let p = slots[i].channel
                        let after = counts[p] - (p == incoming ? 0 : 1)
                        if after >= reserve.limits[p] { eligible.append(i) }
                    }
                    if eligible.isEmpty && demand > capacity {
                        eligible = slots.indices.filter { slots[$0].note != serial }
                    }
                    func order(_ i: Int) -> (Int, Int, UInt64, Int) {
                        let p = slots[i].channel % 16
                        let priority = p == 9 ? 0 : (p < 9 ? p + 1 : p)
                        return (slots[i].releasing ? 0 : 1, profile == Profile.xg ? 0 : -priority, slots[i].note, i)
                    }
                    let expected = eligible.min { order($0) < order($1) } ?? -1
                    var population = VoicePopulation()
                    population.collect(slots)
                    let actual = reserve.replacement(slots, incoming, serial, population)
                    precondition(expected == actual, "Voice reserve selection mismatch")
                    checked += 1
                }
            }
        }
        print("Verified \(checked) saturated XG and SC-55 allocations against a complete search")
    }

    // Reuse one full pool across changes in sender, priority, quota,
    // release stage and holes. Recount on every step in this oracle.
    private static func repeatedAllocation(_ tone: Tone, _ storage: Storage) {
        var checked = 0
        let ch = Channel()
        for capacity in [1, 2, 5, 16, 24, 63, 64, 256, 1024] {
            var pool = try! VoicePool(capacity, storage: storage)
            let slots = pool.slots
            let profile = capacity % 2 == 0 ? Profile.xg : Profile.sc55
            pool.reserve.reset(profile, 0, 32)
            for i in slots.indices {
                slots[i].region = tone.pointee.regions.baseAddress!
                slots[i].channel = 0
                slots[i].note = UInt64(i)
                slots[i].volume.stage = .sustain
            }
            for slot in slots.indices { pool.include(slot) }
            for step in 0..<512 {
                let incoming = step < 64 ? 0 : (step &* 17 &+ step / 5) & 31
                let serial = UInt64(step + capacity)
                let i = (step * 71 + 17) % capacity
                // Switch the reservation policy without touching the voices.
                if step == 260 { pool.reserve.reset(Profile.gm, 0, 32) }
                if step == 281 { pool.reserve.reset(profile, 0, 32) }
                if step % 37 == 22 && profile == Profile.xg { pool.reserve.setXG(incoming, step % 5) }
                if step % 13 == 5 { pool.editing(i).pointee.volume.stage = .release }
                if step % 41 == 27 {
                    slots[i].region = nil
                    pool.trim()
                }
                var population = VoicePopulation()
                let expected: Int
                if let hole = slots.indices.first(where: { slots[$0].region == nil }) {
                    expected = hole
                } else {
                    population.collect(slots)
                    expected = pool.reserve.replacement(slots, incoming, serial, population)
                }
                pool.trigger(ch, tone, incoming, 69, 69, 115, serial, 48_000)
                let actual = slots.indices.first { slots[$0].region != nil && slots[$0].note == serial }
                precondition((actual ?? -1) == expected, "Stale slot population")
                checked += 1
            }
        }
        print("Verified \(checked) transfers against per-note recounts")
    }

    // A partial update must give exactly the same channel mix as rebuilding
    // the zone. Check both source slots and routes from a constant input.
    private static func controllerRoutes(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        let layer = try! storage.make(1) { tone.pointee.regions[0] }
        layer.pointee.gen[.modes] = 1
        layer.pointee.loopBegin = 0
        layer.pointee.loopEnd = layer.pointee.length
        let tables = Tables.shared!
        let rate = 48_000.0
        var checked = 0
        var routes = [[Modulator]()]
        func route(_ src: UInt16, _ dst: Generator, _ other: UInt16 = 0) -> Modulator {
            Modulator(source: src, destination: UInt16(dst.rawValue), amount: 125,
                      amountSource: other, transform: 0)
        }
        for op: UInt16 in [14, 13, 0x81, 0x82, 0x84, 0x8d, 0x87, 0x8b, 0x8a, 0xdb, 0xdd, 0xde,
                            0xc3, 0xc7, 0xca] {
            routes.append([route(op | 0x200, .filterCutoff)])
            routes.append([route(2, .filterQ, op | 0x100)])
        }
        for dst: Generator in [.fineTune, .coarseTune, .scaleTuning, .vibLFOPitch, .attenuation, .pan, .reverb, .chorus] {
            routes.append([route(2, dst)])
        }
        routes.append([route(0x28a, .pan), route(0x87, .fineTune, 0x8b), route(13, .reverb, 0x81)])
        for (index, list) in routes.enumerated() {
            layer.pointee.setModulators(try! storage.copy(list))
            for variant in 0..<4 {
                layer.pointee.defaultMask = variant & 1 == 0 ? 0x3ff : 0x1a9
                var ch = Channel()
                ch.randomPan = variant & 2 != 0
                ch.cc[10] = 97
                var v = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                v.start(ch, tone: tone, layer: layer, part: 0, key: 60, sampleKey: 60,
                        velocity: 81, serial: 1, rate: rate)
                if variant == 3 { v.drumKey.pan = 0 }
                v.randomPosition = -0.25
                v.update(ch, rate, initial: false)
                var reference = v
                for bits: UInt8 in 1...127 {
                    let mask = (bits & 63) | (bits & 64 == 0 ? 0 : ControlChanges.tone)
                    let value = Int(mask) * 41 % 128
                    if mask & ControlChanges.pitch != 0 { ch.bend = value * 129 }
                    if mask & ControlChanges.vibrato != 0 { ch.cc[1] = value; ch.aftertouch = 127 - value }
                    if mask & ControlChanges.level != 0 { ch.cc[7] = 127 - value; ch.cc[11] = value }
                    if mask & ControlChanges.pan != 0 { ch.randomPan = false; ch.cc[10] = value }
                    if mask & ControlChanges.sends != 0 {
                        ch.cc[91] = value
                        ch.cc[93] = 127 - value
                        ch.cc[94] = value / 2
                    }
                    if mask & ControlChanges.auxiliary != 0 {
                        ch.cc[2] = value
                        ch.cc[4] = 127 - value
                        ch.cc[13] = value / 2
                    }
                    if mask & ControlChanges.filter != 0 {
                        ch.cc[71] = value
                        ch.cc[74] = 127 - value
                        ch[.resonance] = ch.cc[71] - 64
                        ch[.brightness] = ch.cc[74] - 64
                        if mask & ControlChanges.level != 0 { ch.cc[67] = value }
                    }
                    v.update(ch, rate, initial: false, fields: mask)
                    reference.update(ch, rate, initial: false)
                    precondition(v.left == reference.left && v.right == reference.right &&
                                 v.gain == reference.gain && v.pitchVibrato == reference.pitchVibrato &&
                                 v.cutoff == reference.cutoff && v.q == reference.q && v.cents == reference.cents &&
                                 v.reverbSend == reference.reverbSend && v.chorusSend == reference.chorusSend &&
                                 v.delaySend == reference.delaySend, "Control route \(index) mask \(mask)")
                    for _ in 0..<24 {
                        let x = v.tick(bank, rate)
                        let y = reference.tick(bank, rate)
                        precondition(x.bitPattern == y.bitPattern, "Control PCM \(index) mask \(mask)")
                    }
                    checked += 1
                }
            }
        }
        print("Verified \(checked) combinations of controller updates and custom routes")
    }

    // Compare the key index with the old full scan. Voice reuse can
    // follow a natural end, a partial reset or stealing on another port.
    // The original key can differ from the SF2 key after drum routing.
    private static func keyIndex(_ tone: Tone, _ storage: Storage) {
        let channel = Channel()
        var seed: UInt64 = 193
        func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(bound))
        }
        var checked = 0
        for n in [1, 2, 7, 63, 64, 65, 127, 128, 129, 256, 1023, 1024] {
            var pool = try! VoicePool(n, storage: storage)
            let slots = pool.slots
            for serial in 1...(4 * n + 500) {
                if serial > n && serial % 5 == 0 {
                    slots[draw(n)].region = nil
                    pool.trim()
                }
                if serial > n && serial % 461 == 0 {
                    let port = draw(2)
                    for i in 0..<pool.limit where slots[i].channel / 16 == port {
                        slots[i].region = nil
                    }
                    pool.trim()
                }
                let part = serial % 3 == 0 ? 31 : draw(32)
                let key = serial % 7 == 0 ? 0 : serial % 3 == 0 ? 127 : draw(128)
                pool.trigger(channel, tone, part, key, 69, 102, UInt64(serial), 48_000)
                for (p, k) in [(part, key), (draw(32), draw(128)), (31, 127), (part ^ 16, key)] {
                    let expected = (0..<pool.limit).filter { i in
                        slots[i].region != nil && slots[i].key == k && slots[i].channel == p
                    }
                    var actual: [Int] = []
                    pool.matching(p, k) { voice in
                        actual.append(slots.baseAddress!.distance(to: voice))
                    }
                    precondition(actual == expected, "Key index capacity \(n), trial \(serial)")
                    let group = slots.indices.filter { slots[$0].region != nil && slots[$0].channel == p }
                    actual.removeAll(keepingCapacity: true)
                    pool.forPart(p) { voice in
                        actual.append(slots.baseAddress!.distance(to: voice))
                    }
                    precondition(actual == group, "Part index capacity \(n), trial \(serial)")
                    checked += 1
                }
            }
        }
        print("Verified \(checked) indexed key searches against full scans")
        print("Verified \(checked) part selections on both ports against full scans")
    }

    static func run() {
        let handle = openBank(CommandLine.arguments[1], nil, 0)!
        defer { freeBank(handle) }
        let bank = UnsafePointer<Bank>(handle).pointee
        let tone = bank.presets.baseAddress!
        let first = tone.pointee.regions[0]
        let tables = Tables.shared!
        let storage = Storage()
        defer { withExtendedLifetime(storage) {} }
        allocation(tone, storage)
        reservedAllocation(tone, storage)
        repeatedAllocation(tone, storage)
        ReplacementChecks.run(tone, storage)
        keyIndex(tone, storage)
        SparseSlotChecks.run(tone, storage)
        controllerRoutes(bank, tone, storage)
        FilterControlChecks.run(bank, tone, storage)
        VLPressureChecks.run()
        VLPressureChecks.controllers(bank, tone, storage)
        ControlScaleChecks.run(tone, storage)
        FilterEnvelopeChecks.run(bank, tone, storage)
        CombinedLFOChecks.run(bank, tone, storage)
        #if arch(arm64)
        MovingPairChecks.run(bank, tone, storage)
        SettledPairChecks.run(bank, tone, storage)
        #endif
        // Rate edits on a held key must preserve the oscillator phase.
        var oscillator = LFO()
        oscillator.setup(48_000, -32_768, 0, 0, 0)
        for i in 1...128 {
            let frame = UInt64(i * 1579)
            let previous = oscillator.value(frame)
            oscillator.setup(48_000, -32_768, 0, Float((i * 3) % 21 - 10), frame)
            precondition(abs(oscillator.value(frame) - previous) < 0.000001)
        }
        let output = try! storage.allocate(Float.self, count: 64)
        let scratch = try! storage.allocate(Float.self, count: Resampler.scratchCount)
        let layer = try! storage.make(1) { first }
        let decoded = try! storage.allocate(Float.self, count: first.length)
        bank.decode(start: first.poolOffset, count: first.length, into: decoded)
        let route = Modulator(source: 0x81, destination: UInt16(Generator.filterCutoff.rawValue),
                              amount: -700, amountSource: 0, transform: 0)
        let custom = try! storage.copy([route])
        var verified = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000] {
            for variant in 0..<256 {
                var r = first
                r.pcm = variant & 1 == 0 ? nil : UnsafePointer(decoded)
                r.gen[.modes] = variant & 2 == 0 ? 1 : 3
                r.loopBegin = 29
                r.loopEnd = r.loopBegin + [1, 7, 32, 85][(variant >> 2) & 3]
                r.gen[.filterCutoff] = variant & 4 == 0 ? 13_500 : 8_400
                r.gen[.filterQ] = variant & 4 == 0 ? 0 : 40
                r.gen[.volDelay] = variant & 8 == 0 ? -12_000 : -32_768
                r.gen[.volAttack] = -11_500
                r.gen[.volHold] = -11_000
                r.gen[.volDecay] = -10_000
                r.gen[.volSustain] = 80
                r.gen[.volRelease] = -6_000
                if variant & 16 != 0 {
                    r.gen[.modEnvPitch] = 200
                    r.gen[.modLFOVolume] = 3
                    r.gen[.modLFOFilter] = 230
                }
                if variant & 32 != 0 { r.setModulators(custom) }
                layer.pointee = r
                var channel = Channel()
                channel.gsPart = (64..<192).contains(variant)
                if variant >= 192 {
                    channel.xgPart = true
                    // Cover early release as well as a settled attack.
                    channel.xgPitch.data = SIMD4(21, variant & 4 == 0 ? 24 : 112, 109, 31)
                } else if variant >= 128 {
                    // Keep default routes in the middle 64 combinations.
                    // In the next 64, make both oscillators affect the mix.
                    for address in [3, 4, 5, 6, 7, 8, 9, 10, 13, 22, 24] {
                        channel.gsControls[address] = 73
                    }
                    channel.gsControls.refresh()
                }
                var voice = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
                // Repeat the same playable range for each controller map.
                let key = 35 + (variant & 63)
                voice.start(channel, tone: tone, layer: layer, part: 0, key: key, sampleKey: key,
                            velocity: 127, serial: 1, rate: rate)
                var scalar = voice
                for block in 0..<70 {
                    if voice.region == nil { break }
                    if block == 51 {
                        voice.off(channel.xgPitch, rate)
                        scalar.off(channel.xgPitch, rate)
                    }
                    if block % 7 == 2 {
                        channel.bend = 7000 + 44 * block
                        channel.cc[1] = block
                        channel.cc[11] = 120 - block
                        channel.aftertouch = block
                        let fields = ControlChanges.pitch | ControlChanges.level | ControlChanges.vibrato
                        voice.update(channel, rate, initial: false, fields: fields)
                        scalar.update(channel, rate, initial: false)
                    }
                    let count = 1 + (block * 23 + variant) % 64
                    let written = voice.render(bank, rate, output, count, scratch: scratch)
                    var i = 0
                    while i < count && scalar.region != nil {
                        let sample = scalar.tick(bank, rate)
                        precondition(i < written && sample.bitPattern == output[i].bitPattern,
                                     "Voice mismatch \(rate) \(variant) \(block) \(i)")
                        i += 1
                    }
                    precondition(i == written && scalar.age == voice.age && scalar.position == voice.position)
                    precondition((scalar.region == nil) == (voice.region == nil))
                    verified += i
                }
            }
        }
        print("Verified \(verified) frames against scalar voice and full controller updates")
    }
}
