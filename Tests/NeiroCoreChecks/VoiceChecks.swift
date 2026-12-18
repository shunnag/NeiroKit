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
                pool.limit = capacity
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
        let scratch = try! storage.allocate(Float.self, count: 96)
        let layer = try! storage.make(1) { first }
        let decoded = try! storage.allocate(Float.self, count: first.end - first.begin)
        bank.decode(start: first.begin, count: first.end - first.begin, into: decoded)
        let route = Modulator(source: 0x81, destination: UInt16(Generator.filterCutoff.rawValue),
                              amount: -700, amountSource: 0, transform: 0)
        let custom = try! storage.copy([route])
        var verified = 0
        for rate: Double in [8_000, 44_100, 48_000, 96_000] {
            for variant in 0..<256 {
                var r = first
                r.pcm = variant & 1 == 0 ? nil : UnsafePointer(decoded)
                r.gen[.modes] = variant & 2 == 0 ? 1 : 3
                r.loopBegin = r.begin + 29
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
                if variant & 32 != 0 { r.modulators = custom }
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
