// SPDX-License-Identifier: MIT

// Melodic layers take the first free slot. SF2 exclusive classes (e.g.
// hi-hats) take the last one. Keep the physical order and skip only the
// contiguous band between the two sets of slots, even during a release.
struct VoiceSlots: Sequence, IteratorProtocol {
    let lower: Int, upper: Int, limit: Int
    private(set) var position = 0

    @inline(__always)
    mutating func next() -> Int? {
        if position == lower { position = upper }
        guard position < limit else { return nil }
        let i = position
        position &+= 1
        return i
    }

    // One slot of lookahead lets the renderer pair consecutive sounding
    // layers even when a released layer has left a hole in the pool.
    @inline(__always)
    mutating func nextSounding(in slots: UnsafeMutableBufferPointer<Voice>) -> Int? {
        while let i = next() {
            if slots[i].region != nil { return i }
        }
        return nil
    }
}

// Keep slot order, including holes, for mixing and voice stealing. A burst
// can fill empty slots in order without rescanning the same occupied prefix.
struct VoicePool {
    let slots: UnsafeMutableBufferPointer<Voice>
    private(set) var limit = 0
    private var occupiedPrefix = 0
    private var lower = 0, upper: Int

    // There may still be holes in either range. A layer is active only
    // while it has a region. Iteration order also determines mixer rounding.
    var indices: VoiceSlots { VoiceSlots(lower: lower, upper: upper, limit: limit) }

    // A single key may combine an ordinary layer with an exclusive
    // layer, or be routed to several parts. Ignore the same gap when
    // finding the earliest attack among the layers just started.
    private var addedBegin = 0, addedEnd = 0
    var additions: VoiceSlots {
        VoiceSlots(lower: max(addedBegin, lower), upper: max(addedBegin, upper),
                   limit: addedEnd, position: addedBegin)
    }
    var reserve = VoiceReserve()
    let vlKeys: UnsafeMutablePointer<VLKeys>
    private var population = VoicePopulation()
    private var replacements: ReplacementIndex
    // Allocate once with the pool. Ordinary voices carry only an empty
    // pointer, and reused slots reset their own VL state at the next attack.
    private let expressions: UnsafeMutablePointer<VLVoice>

    // One bit per physical voice in each row. Rows 0...127 select
    // original MIDI keys. The next 32 select parts on both ports.
    // New attacks move both bits, even if the previous note had
    // the same key and channel. Part changes also retire bits left
    // by ended voices the first time the part is visited.
    private let wordCount: Int
    private let rows: UnsafeMutablePointer<UInt64>

    @inline(__always)
    private func index(_ slot: Int, _ previous: Int, _ row: Int) {
        let chunk = slot >> 6
        let bit = UInt64(1) &<< slot
        rows[previous &* wordCount &+ chunk] &= ~bit
        rows[row &* wordCount &+ chunk] |= bit
    }

    @inline(__always)
    func matching(_ part: Int, _ key: Int, _ action: (UnsafeMutablePointer<Voice>) -> Void) {
        visit(part, key, action, matchingKey: true)
    }

    @inline(__always)
    func forPart(_ part: Int, _ action: (UnsafeMutablePointer<Voice>) -> Void) {
        visit(part, 128 &+ part, action)
    }

    @inline(__always)
    private func visit(_ part: Int, _ row: Int, _ action: (UnsafeMutablePointer<Voice>) -> Void,
                       matchingKey: Bool = false) {
        let words = rows + row &* wordCount
        var base = 0
        while base < limit {
            var bits = words[base >> 6]
            while bits != 0 {
                let i = base &+ bits.trailingZeroBitCount
                bits &= bits &- 1
                let voice = slots.baseAddress! + i
                if voice.pointee.region != nil {
                    if !matchingKey || voice.pointee.channel == part {
                        assert(voice.pointee.channel == part)
                        action(editing(i))
                    }
                } else if !matchingKey {
                    // Do not write a cached copy of the word back. A
                    // legato update can reassign an individual key bit.
                    words[base >> 6] &= ~(UInt64(1) &<< i)
                }
            }
            base &+= 64
        }
    }

    init(_ count: Int, storage: Storage) throws {
        guard let tables = Tables.shared else { throw Failure.noMemory }
        let empty = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
        upper = count
        slots = try storage.buffer(repeating: empty, count: count)
        expressions = try storage.buffer(repeating: VLVoice(), count: count).baseAddress!
        vlKeys = try storage.make(32) { VLKeys() }
        replacements = try ReplacementIndex(count, storage)
        wordCount = (count + 63) >> 6
        rows = try storage.buffer(repeating: UInt64(0), count: (128 + 32) * wordCount).baseAddress!
    }

    mutating func trackAdditions() {
        addedBegin = slots.count
        addedEnd = 0
    }

    mutating func include(_ index: Int) {
        if index >= lower && index < upper {
            if index == lower { lower = index + 1 } else { upper = index }
        }
        limit = max(limit, index + 1)
        addedBegin = min(addedBegin, index)
        addedEnd = max(addedEnd, index + 1)
    }

    mutating func trim() {
        replacements.clear()
        population.parts = 0
        occupiedPrefix = 0
        if upper < limit {
            while limit > upper && slots[limit - 1].region == nil { limit -= 1 }
            if upper == limit {
                upper = slots.count
            } else {
                while slots[upper].region == nil { upper += 1 }
            }
        }
        while lower > 0 && slots[lower - 1].region == nil { lower -= 1 }
        if upper >= limit { limit = lower }
    }

    @inline(__always)
    func editing(_ i: Int) -> UnsafeMutablePointer<Voice> {
        replacements.invalidate(i)
        return slots.baseAddress! + i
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
        let grouped = replacements.useGroups(slots.count)
        if !reserve.active {
            population.parts = 0
            return grouped ? replacements.oldest(slots) : oldestSlot()
        }
        if population.parts == 0 { population.collect(slots) }
        if population.parts == 1 << part { return grouped ? replacements.oldest(slots) : oldestSlot() }
        let i = grouped
            ? replacements.reserved(slots, reserve, part, serial, population)
            : reserve.replacement(slots, part, serial, population)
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
        // A layer with an exclusive class chokes older members on
        // this part. Finish those envelopes before ranking any victim.
        forPart(part) { voice in
            guard voice.pointee.note != serial, voice.pointee.preset == tone,
                  voice.pointee.region?.pointee.gen[.exclusiveClass] == group else { return }
            voice.pointee.pressed = false
            voice.pointee.sostenuto = false
            voice.pointee.volume.finish(Int(rate * 0.005))
        }

        // Exclusive layers take the last free slot. The prefix already
        // searched by ordinary layers stays occupied until the next trim.
        var end = slots.count
        while end > occupiedPrefix {
            end -= 1
            if slots[end].region == nil { return end }
        }
        return fullSlot(part, serial)
    }

    // Roland describes Limited Multi as partial overlap without specifying
    // a polyphony or envelope curve. Approximate it with the new strike
    // plus the most recent one. A layered stereo strike has a single serial.
    @inline(never)
    private func limitOverlap(_ part: Int, _ key: Int, _ rate: Double) {
        var latest: UInt64 = 0
        var multiple = false
        matching(part, key) { voice in
            let serial = voice.pointee.note
            if latest != 0 && latest != serial { multiple = true }
            latest = max(latest, serial)
        }
        guard multiple else { return }
        let frames = Int(rate * 0.005)
        matching(part, key) { voice in
            if voice.pointee.note == latest { return }
            voice.pointee.pressed = false
            voice.pointee.sostenuto = false
            // A rapid roll should not keep restarting the same short fade.
            if !voice.pointee.releasing || voice.pointee.volume.remaining > frames {
                voice.pointee.volume.finish(frames)
            }
        }
    }

    // SC-88Pro p.191 and MU100 MIDI Data Format 1.2.16. Select one
    // sounding strike and transfer all its surviving layers together.
    // A released tail cannot take the gate of the new note.
    @inline(never)
    func connect(_ ch: Channel, _ tone: Tone, _ part: Int, from source: Int, to key: Int,
                 sampleKey: Int, velocity: Int, serial: UInt64, time: Int, rate: Double) -> Bool {
        var held: UInt64 = 0
        // A fallback may use the same preset as a regular XG instrument.
        // Board membership belongs to the original strike.
        let vl = ch.usesVL, sg = ch.usesSG
        matching(part, source) { v in
            if v.pointee.preset == tone && !v.pointee.percussion && !v.pointee.releasing &&
                v.pointee.userEdits == ch.user.modify && v.pointee.vl == vl && v.pointee.sg == sg {
                held = max(held, v.pointee.note)
            }
        }
        guard held != 0 else { return false }
        var playable = false
        tone.pointee.play(key: sampleKey, velocity: velocity) { _ in playable = true; return false }
        guard playable else { return false }
        if ch.assignment == .limited && !ch.mono && source != key { limitOverlap(part, key, rate) }
        matching(part, source) { v in
            guard v.pointee.note == held && !v.pointee.releasing else { return }
            index(slots.baseAddress!.distance(to: v), source, key)
            v.pointee.connect(ch, key: key, serial: serial, time: time, rate: rate)
        }
        return true
    }

    mutating func trigger(_ ch: Channel, _ tone: Tone, _ part: Int, _ key: Int,
                          _ sampleKey: Int, _ velocity: Int, _ serial: UInt64, _ rate: Double) {
        var instant = false, delayed = false
        var limitPrior = ch.assignment == .limited && !ch.mono
        tone.pointee.play(key: sampleKey, velocity: velocity) { layer in
            // A velocity or key gap in an SF2 does not count as a strike.
            if limitPrior {
                limitOverlap(part, key, rate)
                limitPrior = false
            }
            let i = allocate(part, tone, layer, serial, rate)
            if i < 0 || (slots[i].region != nil && slots[i].note == serial) { return false }
            index(i, slots[i].key, key)
            index(i, 128 &+ slots[i].channel, 128 &+ part)
            slots[i].start(ch, tone: tone, layer: layer, part: part, key: key,
                           sampleKey: sampleKey, velocity: velocity, serial: serial, rate: rate,
                           expression: expressions + i)
            // Preserve the shared SF2 default lead-in. From then on, a
            // longer volume delay gates the wave without restarting it.
            if slots[i].onsetFrame == 0 { instant = true }
            else if !instant {
                slots[i].sampleLead = UInt16((rate / 1024).rounded())
                delayed = true
            }
            include(i)
            return true
        }
        // A zero-delay region can occur after its companions in the SF2.
        // Revisit only mixed starts, never an older strike of the same key.
        if instant && delayed {
            matching(part, key) { v in
                if v.pointee.note == serial { v.pointee.sampleLead = 0 }
            }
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
        if ch.usesSG, let boards = sgBoards, boards.mask & (1 << part) == 0 { return nil }
        var sampleKey = key
        if let kit = ch.drum {
            if !kit.pointee.keys[key].noteOn { return nil }
            if ch.tone.percussion == .drums {
                guard let target = mapping.xgDrum(tone, &sampleKey) else { return nil }
                tone = target
            } else if ch.tone.percussion == .xgDrums || ch.tone.percussion == .partialStandard {
                if key < 29 && tone.pointee.sharedXGKeys & (1 << key) != 0, let base = mapping.standardXG {
                    tone = base
                }
            } else if ch.tone.percussion == .gsUser {
                guard let set = ch.tone.userSet,
                      let target = mapping.userDrum(set, ch.tone.request.map, &sampleKey) else { return nil }
                tone = target
            } else if ch.tone.percussion == .gsShared {
                if tone.pointee.gsKit.needs(key), let other = mapping.sharedGS { tone = other }
            } else if ch.tone.percussion == .gsDance {
                tone = mapping.danceKit(tone, key)
            } else if ch.tone.percussion == .sakura {
                guard let target = mapping.sakura(&sampleKey) else { return nil }
                tone = target
            } else if ch.tone.percussion.isGM2 {
                guard let target = mapping.gm2Drum(ch.tone, tone, &sampleKey) else { return nil }
                tone = target
            } else if ch.tone.percussion != .native {
                guard let pc = ch.tone.percussion.effectProgram(key) else { return nil }
                let layout = mapping.bank.layout
                let kit = tone.pointee.program
                // A recognized flat XG kit plays its own keys first.
                // Do not fill velocity gaps on a key it already owns.
                let keys = kit == 98 ? layout.flatKits.first : (kit == 99 ? layout.flatKits.second : 0)
                if keys & (1 << key) != 0 {
                    sampleKey = key
                } else if let mapped = PercussionMap.effectKey(pc, layout.gsKitKeys),
                          let gs = kit == 56 ? tone : mapping.bank.find(128, 56) {
                    tone = gs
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
        } else if mapping.extendMelodicRange && ch.tone.source == .midi &&
                    ch.tone.request.map != Profile.mt32 &&
                    ((ch.tone.request.kind == Kind.melodic && (ch.user.source?.program ?? ch.tone.request.program) < 120) ||
                     (ch.tone.request.kind == Kind.vl && tone.pointee.bank == 0)) {
            // Keep the attack, expression and Note Off on the input
            // key. Only the lookup into the preset moves to its edge.
            sampleKey = min(Int(tone.pointee.lastKey), max(Int(tone.pointee.firstKey), key))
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
    private mutating func startNote(_ ch: inout Channel, _ part: Int, _ key: Int, _ input: Int) {
        guard let (tone, sampleKey, velocity) = noteTarget(ch, part, key, input) else { return }
        let drum = ch.drum?.pointee.hit(ch.tone, key)
        let assigned = vlBoards.mask & (1 << part) != 0 && ch.usesVL
        let remember = ch.mono && ch.usesVL
        let sg = ch.usesSG
        if assigned || remember || sg {
            // A gap in the SF2 cannot claim a board or cancel a held note.
            var playable = false
            tone.pointee.play(key: sampleKey, velocity: velocity) { _ in playable = true; return false }
            guard playable else { return }
            if remember { voices.vlKeys[part].press(key, input) }
        }
        let mono = ch.mono && !(drum != nil && Profile.isXG(mode(part)))
        let single = ch.assignment == .single || (ch.assignment == .instrument && drum?.single == true)
        let group = drum?.group ?? 0
        noteSerial &+= 1
        let serial = noteSerial
        var connected = false
        if drum == nil && (ch.portamentoSource >= 0 || (mono && ch.xgPart && ch.cc[65] >= 64 && ch.lastKey >= 0)) {
            let explicit = ch.portamentoSource >= 0
            let source = explicit ? ch.portamentoSource : ch.lastKey
            let instant = explicit && Profile.isXG(mode(part))
            if instant || ch.gsPart || (ch.xgPart && !explicit) {
                connected = voices.connect(ch, tone, part, from: source, to: key, sampleKey: sampleKey,
                                           velocity: velocity, serial: serial, time: instant ? 0 : ch.cc[5], rate: rate)
            }
            if instant {
                // Even without a sounding source, CC84 overrides a
                // simultaneous CC65 slide for exactly one XG attack.
                ch.lastKey = -1
                ch.portamentoSource = -1
            }
        }
        if sg && !mono {
            // PLG100-SG is monophonic. Keep every layer of a connected
            // strike and any ordinary notes still using the same preset.
            let frames = Int(rate * 0.005)
            voices.forPart(part) { v in
                if v.pointee.sg && v.pointee.note != serial { v.pointee.endSG(frames) }
            }
        } else if single && !mono && group == 0 {
            voices.matching(part, key) { v in
                if v.pointee.note == serial || v.pointee.sg { return }
                v.pointee.pressed = false
                v.pointee.sostenuto = false
                v.pointee.volume.finish(Int(rate * 0.005))
            }
        } else if mono || group != 0 {
            voices.forPart(part) { v in
                if v.pointee.note == serial { return }
                if mono || (single && v.pointee.key == key) || (group != 0 && v.pointee.drumKey.group == group) {
                    // Explicit part mono mode can also meet an SG fade.
                    // A later strike must not reset its remaining time.
                    if v.pointee.sg {
                        v.pointee.endSG(Int(rate * 0.005))
                        return
                    }
                    v.pointee.pressed = false
                    v.pointee.sostenuto = false
                    v.pointee.volume.finish(Int(rate * 0.005))
                }
            }
        }
        if !connected { voices.trigger(ch, tone, part, key, sampleKey, velocity, serial, rate) }
        if assigned { voices.limitVL(part, to: vlBoards.capacity(part), rate: rate) }
        ch.lastKey = key
        ch.portamentoSource = -1
    }

    mutating func noteOff(_ part: Int, _ key: Int) {
        // Release the gated layers of the oldest still-depressed Note On.
        // On a mixed XG drum hit an unlooped layer may decay on its own.
        var first = UInt64.max
        voices.matching(part, key) { v in
            if v.pointee.pressed && v.pointee.drumKey.noteOff {
                first = min(first, v.pointee.note)
            }
        }
        if channels[part].mono && channels[part].usesVL &&
            resumeVL(part, key, sounding: first != UInt64.max) { return }
        voices.matching(part, key) { v in
            if v.pointee.note == first && v.pointee.drumKey.noteOff {
                v.pointee.pressed = false
                if !v.pointee.sostenuto && channels[part].cc[64] < 64 {
                    v.pointee.off(channels[part], rate)
                }
            }
        }
    }

    func release(_ part: Int, ignorePedals: Bool) {
        voices.vlKeys[part].clear()
        let ch = channels[part]
        voices.forPart(part) { v in
            v.pointee.pressed = false
            if ignorePedals { v.pointee.sostenuto = false }
            if ignorePedals || (!v.pointee.sostenuto && ch.cc[64] < 64) { v.pointee.off(ch, rate) }
        }
    }

    func update(_ part: Int, _ changes: UnsafeMutablePointer<ControlChanges>? = nil,
                _ fields: UInt8 = ControlChanges.all) {
        if let changes {
            changes.pointee.pending |= 1 << part
            changes.pointee.fields[part] |= fields
            return
        }
        let ch = channels[part]
        voices.forPart(part) { v in
            v.pointee.update(ch, rate, initial: false, fields: fields)
        }
    }
}
