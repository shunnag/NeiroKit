// SPDX-License-Identifier: MIT

// Keep slot order, including holes, for mixing and voice stealing. A burst
// can fill empty slots in order without rescanning the same occupied prefix.
struct VoicePool {
    let slots: UnsafeMutableBufferPointer<Voice>
    var limit = 0, occupiedPrefix = 0
    var addedBegin = 0, addedEnd = 0
    var reserve = VoiceReserve()
    private var population = VoicePopulation()

    init(_ count: Int, storage: Storage) throws {
        guard let tables = Tables.shared else { throw Failure.noMemory }
        let empty = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
        slots = try storage.buffer(repeating: empty, count: count)
    }

    mutating func trackAdditions() {
        addedBegin = slots.count
        addedEnd = 0
    }

    mutating func include(_ index: Int) {
        limit = max(limit, index + 1)
        addedBegin = min(addedBegin, index)
        addedEnd = max(addedEnd, index + 1)
    }

    mutating func trim() {
        population.parts = 0
        occupiedPrefix = 0
        while limit > 0 && slots[limit - 1].region == nil { limit -= 1 }
    }

    // A non-exclusive layer with no holes has no group side effects.
    // Keep the best note and stage in registers throughout the scan.
    @inline(never)
    private func oldestSlot() -> Int {
        var choice = 0, fading = slots[0].releasing, oldest = slots[0].note
        for i in 1..<slots.count {
            let released = slots[i].releasing
            let note = slots[i].note
            if released != fading ? released : note < oldest {
                choice = i
                fading = released
                oldest = note
            }
        }
        return choice
    }

    @inline(never)
    private mutating func fullSlot(_ part: Int, _ serial: UInt64) -> Int {
        if !reserve.active {
            population.parts = 0
            return oldestSlot()
        }
        if population.parts == 0 { population.collect(slots) }
        if population.parts == 1 << part { return oldestSlot() }
        let i = reserve.replacement(slots, part, serial, population)
        if i >= 0 { population.move(slots[i].channel, part) }
        return i
    }

    private mutating func allocate(_ part: Int, _ tone: Tone, _ layer: Layer, _ serial: UInt64, _ rate: Double) -> Int {
        let group = layer.pointee.gen[.exclusiveClass]
        if group == 0 {
            while occupiedPrefix < limit && slots[occupiedPrefix].region != nil { occupiedPrefix += 1 }
            if occupiedPrefix < slots.count { return occupiedPrefix }
            return fullSlot(part, serial)
        }
        var candidate = -1
        for i in slots.indices {
            guard let r = slots[i].region else { candidate = i; continue }
            if group != 0 && slots[i].note != serial && slots[i].channel == part &&
                slots[i].preset == tone && r.pointee.gen[.exclusiveClass] == group {
                slots[i].pressed = false
                slots[i].sostenuto = false
                slots[i].volume.finish(Int(rate * 0.005))
            }
            if candidate >= 0 && slots[candidate].region == nil { continue }
            // Prefer a fading voice, then the oldest. Preserve new layers.
            if candidate < 0 || (slots[i].releasing && !slots[candidate].releasing) ||
                (slots[i].releasing == slots[candidate].releasing && slots[i].note < slots[candidate].note) {
                candidate = i
            }
        }
        if candidate >= 0 && slots[candidate].region != nil {
            if reserve.active { return fullSlot(part, serial) }
            population.parts = 0
        }
        return candidate
    }

    mutating func trigger(_ ch: Channel, _ tone: Tone, _ part: Int, _ key: Int,
                          _ sampleKey: Int, _ velocity: Int, _ serial: UInt64, _ rate: Double) {
        tone.pointee.play(key: sampleKey, velocity: velocity) { layer in
            let i = allocate(part, tone, layer, serial, rate)
            if i < 0 || (slots[i].region != nil && slots[i].note == serial) { return false }
            slots[i].start(ch, tone: tone, layer: layer, part: part, key: key,
                           sampleKey: sampleKey, velocity: velocity, serial: serial, rate: rate)
            include(i)
            return true
        }
    }
}

extension Synth {
    // Share the routing calculation with the read-only host query. Do not
    // scan regions here. The voice allocator walks matching layers once.
    @inline(__always)
    func noteTarget(_ ch: Channel, _ part: Int, _ key: Int, _ velocity: Int) -> (Tone, Int, Int)? {
        guard var tone = ch.preset, key >= ch.lowKey, key <= ch.highKey,
              velocity >= ch.lowVelocity, velocity <= ch.highVelocity else { return nil }
        var sampleKey = key
        if let kit = ch.drum {
            if !kit.pointee.keys[key].noteOn { return nil }
            if ch.tone.percussion == .drums {
                guard let target = mapping.xgDrum(tone, &sampleKey) else { return nil }
                tone = target
            } else if ch.tone.percussion != .native && ch.tone.percussion != .xgDrums {
                guard let pc = ch.tone.percussion.effectProgram(key) else { return nil }
                if let mapped = PercussionMap.effectKey(pc, mapping.bank.layout.gsKitKeys) {
                    sampleKey = mapped
                } else {
                    guard let effect = mapping.kitEffect(ch.tone.request.map, pc) else { return nil }
                    tone = effect
                    sampleKey = effect.pointee.percussionKey
                }
            } else if mode(part) == Profile.mt32 && ch.selection.resolution != Resolution.direct {
                guard let rhythm = mt32Rhythm(ch, &sampleKey) else { return nil }
                tone = rhythm
            }
        }
        var velocity = velocity
        if ch.velocityDepth != 64 || ch.velocityOffset != 64 {
            velocity = min(127, max(1, velocity * ch.velocityDepth / 64 + 2 * (ch.velocityOffset - 64)))
        }
        return (tone, sampleKey, velocity)
    }

    mutating func noteOn(_ part: Int, _ key: Int, _ velocity: Int) {
        // Pass the existing channel in place. Snapshotting its controller
        // tables on the stack for each key is avoidable on a serial render thread.
        let receiver = channels + part
        startNote(&receiver.pointee, part, key, velocity)
    }

    @inline(never)
    private mutating func startNote(_ ch: inout Channel, _ part: Int, _ key: Int, _ velocity: Int) {
        guard let (tone, sampleKey, velocity) = noteTarget(ch, part, key, velocity) else { return }
        let drum = ch.drum?.pointee.keys[key]
        let mono = ch.mono && !(drum != nil && Profile.isXG(mode(part)))
        let single = ch.assignment == .single || (ch.assignment == .instrument && drum?.single == true)
        let group = drum?.group ?? 0
        let slots = voices.slots
        if mono || single || group != 0 {
            for i in 0..<voices.limit where slots[i].region != nil && slots[i].channel == part {
                if mono || (single && slots[i].key == key) || (group != 0 && slots[i].drumKey.group == group) {
                    slots[i].pressed = false
                    slots[i].sostenuto = false
                    slots[i].volume.finish(Int(rate * 0.005))
                }
            }
        }
        noteSerial &+= 1
        voices.trigger(ch, tone, part, key, sampleKey, velocity, noteSerial, rate)
        ch.lastKey = key
        ch.portamentoSource = -1
    }

    func noteOff(_ part: Int, _ key: Int) {
        // Release the gated layers of the oldest still-depressed Note On.
        // On a mixed XG drum hit an unlooped layer may decay on its own.
        var first = UInt64.max
        let slots = voices.slots
        for i in 0..<voices.limit where slots[i].region != nil && slots[i].channel == part &&
            slots[i].key == key && slots[i].pressed && slots[i].drumKey.noteOff {
            first = min(first, slots[i].note)
        }
        for i in 0..<voices.limit where slots[i].region != nil && slots[i].note == first &&
            slots[i].channel == part && slots[i].key == key && slots[i].drumKey.noteOff {
            slots[i].pressed = false
            if !slots[i].sostenuto && channels[part].cc[64] < 64 { slots[i].off(channels[part].xgPitch, rate) }
        }
    }

    func release(_ part: Int, ignorePedals: Bool) {
        let slots = voices.slots
        for i in 0..<voices.limit where slots[i].region != nil && slots[i].channel == part {
            slots[i].pressed = false
            if ignorePedals { slots[i].sostenuto = false }
            if ignorePedals || (!slots[i].sostenuto && channels[part].cc[64] < 64) { slots[i].off(channels[part].xgPitch, rate) }
        }
    }

    func update(_ part: Int, _ changes: UnsafeMutablePointer<ControlChanges>? = nil,
                _ fields: UInt8 = ControlChanges.all) {
        if let changes {
            changes.pointee.pending |= 1 << part
            changes.pointee.fields[part] |= fields
            return
        }
        let slots = voices.slots, ch = channels[part]
        for i in 0..<voices.limit where slots[i].region != nil && slots[i].channel == part {
            slots[i].update(ch, rate, initial: false, fields: fields)
        }
    }
}
