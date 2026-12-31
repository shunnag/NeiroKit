// SPDX-License-Identifier: MIT
import NeiroCore

private extension Request {
    func selection(_ resolution: UInt8, _ reason: UInt8 = 0) -> NeiroSelection {
        NeiroSelection(map: UInt8(map), kind: UInt8(kind), msb: UInt8(msb), lsb: UInt8(lsb),
                       program: UInt8(truncatingIfNeeded: program), resolution: resolution,
                       bank: 0, preset: 0, has_preset: 0, reason: reason)
    }
}

extension Synth {
    var gsProfile: Int {
        (Profile.sc55...Profile.pro).contains(preferred) ? preferred : Profile.pro
    }

    mutating func reset() {
        sensing = ActiveSensing()
        mapping.users.reset()
        mapping.userKits.reset()
        userEffects.reset()
        streams[0].reset()
        streams[1].reset()
        dual = false
        initialize(0, preferred, keepDefaults: false)
    }

    mutating func initialize(_ port: Int, _ profile: Int, keepDefaults: Bool) {
        let start = dual ? port * 16 : 0, end = dual ? start + 16 : 32
        if !dual { noteSerial = 0 }
        vlBoards = XGBoards()
        sgBoards = nil
        // An automatically detected GM1 stream can switch back to XG.
        // Keep the MU voice map across System On, even while GM is active.
        if !keepDefaults || dual || (profile != Profile.xg && profile != Profile.gm) {
            mu = MUSettings()
            mapping.vlSlots = VLSlots()
        }
        voices.reserve.reset(profile, start, end)
        if start == 0 { voiceFilters.pointee.reset() }
        modules[dual ? port : 0].reset(profile, dual)
        for i in voices.indices where (start..<end).contains(voices.slots[i].channel) {
            voices.slots[i].region = nil
        }
        voices.trim()
        for i in (start / 8)..<(end / 8) {
            // Before the first program change both shared sets receive
            // DT1 edits against the standard kit, even with no listeners.
            sharedDrums[i].reset(gm: profile == Profile.gm, xg: profile == Profile.xg,
                                 gs: GSDrumGroups.layout(profile))
        }
        for i in start..<end {
            voices.vlKeys[i].clear()
            localDrums[i].reset(gm: profile == Profile.gm2, xg: profile == Profile.xg)
            let map = keepDefaults ? channels[i].mapZero :
                (preferred == Profile.map55 ? 1 : preferred == Profile.sc88 ? 2 : 3)
            // All melodic parts start with the same program, receive
            // switches and routing. Reuse the first part when the map agrees.
            // MT-32 uses its own programs, keyed to the part number.
            if i != start && i % 16 != 9 && map == channels[start].mapZero && profile != Profile.mt32 {
                channels[i] = channels[start]
                channels[i].input = i
                continue
            }
            var ch = Channel()
            ch.mapZero = map
            ch.input = i
            ch.xgPart = profile == Profile.xg
            ch.gsPart = Profile.isGS(profile)
            ch.rhythm = i % 16 == 9 ? 1 : 0
            if profile == Profile.gm {
                ch.receive[.bankSelect] = false
                ch.receive[.nonRegistered] = false
            } else if profile != Profile.auto {
                ch.cc[91] = 40
                if profile == Profile.gm2 {
                    ch.cc[0] = ch.rhythm == 0 ? 121 : 120
                } else if ch.gsPart {
                    // ASSIGN MODE is initialized from the part's default
                    // map. Subsequent bank changes are not parameter resets.
                    let early = profile == Profile.sc55 || map == 1
                    ch.assignment = early && ch.rhythm != 0 ? .single : .limited
                } else if Profile.isXG(profile) {
                    if Profile.isLite(profile) {
                        ch.receive[.polyPressure] = false
                        ch.receive[.channelPressure] = false
                        ch.receive[.nonRegistered] = false
                    }
                    // MU80 Multi mode starts A10 on DrumS1 and B10 on DrumS3.
                    ch.assignment = .single
                    if ch.rhythm != 0 {
                        ch.cc[0] = 127
                        ch.rhythm = i < 16 ? 2 : 4
                        ch.assignment = .instrument
                    }
                }
            }
            channels[i] = ch
            if ch.rhythm == 0 && profile != Profile.mt32 { choose(i, 0) }
        }
        // Seed the two PLG100-VL pressure parameters only after the
        // channel copies. Parts on port B must keep their own defaults.
        // Regular XG edits and snapshots then use the same state as if
        // the host sent 09 pp 03 02 and 09 pp 04 7F after XG System On.
        if profile == Profile.xg && mapping.useBreathForVLPressure {
            for part in 0..<16 {
                _ = channels[part].vlControls.set(3, 2)
                _ = channels[part].vlControls.set(4, 127)
            }
        }
        // A kit change may update all parts attached to the old kit.
        // Detach every part in the reset range before choosing a kit.
        if profile == Profile.mt32 {
            for i in start..<end { initMT32(i) }
        } else {
            choose(start + 9, 0)
            if end - start == 32 { choose(25, 0) }
        }
        rebuildReceivers()
    }

    // One bit per destination part. Rebuild from the channels after a
    // reset or restore. Disabled inputs use values outside 0...31.
    func rebuildReceivers() {
        receivers.update(repeating: 0, count: 32)
        for i in 0..<32 {
            let input = channels[i].input
            if input < 32 { receivers[input] |= 1 << i }
        }
    }

    func setInput(_ part: Int, _ input: Int) {
        let old = channels[part].input
        if old == input { return }
        release(part, ignorePedals: true)
        if old < 32 { receivers[old] &= ~(1 << part) }
        if input < 32 { receivers[input] |= 1 << part }
        channels[part].input = input
    }

    func tune(_ port: Int) {
        let m = dual ? port : 0
        for i in 0..<32 where bus(i) == m {
            channels[i].masterCents = modules[m].tuning.plusProduct(100, Float(modules[m].transpose))
            update(i)
        }
    }

    func choose(_ part: Int, _ program: Int, programChange: Bool = false) {
        let receiver = channels + part
        choose(part, &receiver.pointee, program, programChange)
    }

    @inline(never)
    private func choose(_ part: Int, _ ch: inout Channel, _ program: Int, _ programChange: Bool) {
        var program = program
        let profile = mode(part), msb = ch.cc[0], lsb = ch.cc[32]
        var map = profile, kind = ch.rhythm == 0 ? Kind.melodic : Kind.drum
        if Profile.isXG(profile) {
            // Kits, effects and melodic variations have separate namespaces.
            kind = switch msb {
            case 0: Kind.melodic
            case 33, 81, 97: Kind.vlAddress(msb, lsb) ? Kind.vl : Kind.sfx
            case 82: Kind.sgAddress(profile, msb, lsb) ? Kind.sg : Kind.sfx
            case 126: Kind.sfxKit
            case 127: Kind.drum
            default: Kind.sfx
            }
        } else if profile == Profile.gm2 {
            // Switch parts only at Program Change. A pending bank must
            // leave both the current voice and its percussion routing intact.
            if msb == 120 { kind = Kind.drum }
            if msb == 121 { kind = Kind.melodic }
        } else if (Profile.map55...Profile.pro).contains(profile) ||
                    (profile == Profile.auto && (1...3).contains(lsb)) {
            let number = (1...3).contains(lsb) ? lsb : ch.mapZero
            map = number == 1 ? Profile.map55 : number == 2 ? Profile.sc88 : Profile.pro
        }
        var request = Request(map: map, kind: kind, msb: msb, lsb: lsb, program: program)
        var choice = mapping.resolve(request, ch.lastLSB, mu.map)
        var address = ToneAddress(source: .midi, percussion: choice.percussion, request: request, previousLSB: ch.lastLSB)
        ch.selection = request.selection(choice.resolution, choice.reason)

        // A missing kit keeps the last playable kit, even after a melody.
        if choice.resolution == Resolution.retained && kind == Kind.drum &&
            (ch.drum == nil || ch.preset != ch.lastKit || ch.lastKit == nil) {
            if let kit = ch.lastKit {
                choice.preset = kit
                address = ch.kitTone
            } else {
                request.program = 0
                address.request = request
                choice = mapping.resolve(request, ch.lastLSB, mu.map)
                address.percussion = choice.percussion
                ch.selection.resolution = choice.preset != nil ? Resolution.fallback : Resolution.silent
            }
            program = ch.kitProgram
        } else if choice.resolution == Resolution.retained {
            return
        }

        if ch.usesVL { voices.vlKeys[part].clear() }
        ch.preset = choice.preset
        ch.tone = address
        ch.user = choice.user
        ch.program = program
        if kind == Kind.melodic && Profile.isXG(profile) && choice.preset != nil {
            ch.lastLSB = choice.variation
        }
        ch.drum = nil
        if kind == Kind.drum || kind == Kind.sfxKit {
            if kind == Kind.drum && choice.preset != nil {
                ch.lastKit = choice.preset
                ch.kitTone = address
                ch.kitProgram = program
            }
            let kit: Kit
            if profile == Profile.gm2 {
                // Each part owns its kit. A change on channel 11 must not
                // replace the kit on channel 10, even when both use CC0 120.
                ch.rhythm = 1
                kit = localDrums + part
            } else if Profile.isXG(profile) {
                if ch.rhythm == 0 { ch.rhythm = 1 }
                kit = ch.rhythm >= 2 ? sharedDrums + (ch.rhythm - 2) : localDrums + part
            } else {
                kit = sharedDrums + ((part / 16) * 2 + ch.rhythm - 1)
            }
            ch.drum = kit
            // MU100 MIDI data format, table 1-11. An accepted program
            // change initializes a shared setup even for the same kit.
            // Simply attaching a part must keep prior edits intact.
            let sharedChange = profile == Profile.xg && ch.rhythm >= 2 && programChange
            let different = kit.pointee.preset != ch.preset || kit.pointee.tone.percussion != address.percussion
            let previous = kit.pointee.tone.request
            let groups = GSDrumGroups.layout(address.request.map, address.request.program)
            let prior = kit.pointee.preset == nil ? GSDrumGroups.layout(profile) :
                GSDrumGroups.layout(previous.map, previous.program)
            let newSet = kit.pointee.tone.userSet != address.userSet
            let scratches = address.extendedScratches
            if sharedChange || groups != prior || newSet || (different && kit.pointee.preset != nil) ||
                scratches != kit.pointee.tone.extendedScratches {
                kit.pointee.resetKeys(gm: profile == Profile.gm || profile == Profile.gm2,
                                      xg: profile == Profile.xg, gs: groups,
                                      extendedScratches: scratches)
                if let set = address.userSet { mapping.userKits.load(set, into: kit) }
                if profile == Profile.xg && ch.rhythm >= 2 { voiceFilters.pointee.reset(ch.rhythm - 2) }
            }
            kit.pointee.preset = ch.preset
            kit.pointee.tone = ch.preset != nil ? address : ToneAddress()
            if sharedChange || !Profile.isXG(profile) {
                for i in 0..<32 where i != part && channels[i].drum == kit {
                    channels[i].preset = ch.preset
                    channels[i].tone = address
                    channels[i].user = GSUserTone()
                    channels[i].program = program
                    channels[i].selection = ch.selection
                    // The last ordinary drum kit remains the fallback
                    // after a temporary switch to an SFX kit.
                    if kind == Kind.drum {
                        channels[i].lastKit = ch.preset
                        channels[i].kitTone = kit.pointee.tone
                        channels[i].kitProgram = program
                    }
                }
            }
        } else if Profile.isXG(profile) || profile == Profile.gm2 {
            ch.rhythm = 0
        }
    }

    func setRhythm(_ part: Int, _ rhythm: Int) {
        if Profile.isXG(mode(part)) {
            if rhythm > 5 { return }
            if rhythm >= 2 {
                let target = sharedDrums + (rhythm - 2)
                // The setup outlives its last user. Reuse its MIDI
                // address, including the SFX bank, on the next join.
                let source = target.pointee.tone
                if source.source == .midi && target.pointee.preset != nil {
                    channels[part].rhythm = rhythm
                    channels[part].cc[0] = source.request.msb
                    channels[part].cc[32] = source.request.lsb
                    choose(part, source.request.program)
                    return
                }
            }
            channels[part].rhythm = rhythm
            channels[part].cc[0] = rhythm != 0 ? 127 : 0
            channels[part].cc[32] = 0
            choose(part, rhythm == 0 ? 0 : channels[part].kitProgram)
            return
        }
        if rhythm > 2 || channels[part].rhythm == rhythm { return }
        channels[part].rhythm = rhythm
        channels[part].cc[0] = 0
        if rhythm != 0 {
            let target = sharedDrums + ((part / 16) * 2 + rhythm - 1)
            for i in 0..<32 where channels[i].drum == target {
                let other = channels[i]
                channels[part].drum = target
                channels[part].preset = other.preset
                channels[part].lastKit = other.preset
                channels[part].tone = other.tone
                channels[part].user = GSUserTone()
                channels[part].kitTone = other.preset != nil ? other.tone : ToneAddress()
                channels[part].program = other.program
                channels[part].kitProgram = other.program
                channels[part].selection = other.selection
                return
            }
        }
        channels[part].drum = nil
        choose(part, 0)
    }

    func select(_ part: Int, _ p: Tone) {
        voices.vlKeys[part].clear()
        let b = p.pointee.bank, program = p.pointee.program, profile = mode(part)
        let xg = Profile.isXG(profile)
        var ch = channels[part]
        ch.preset = p
        ch.user = GSUserTone()
        ch.tone = ToneAddress(source: .direct, bank: b, program: program)
        ch.program = Int(UInt8(truncatingIfNeeded: program))
        ch.rhythm = b == 128 || (profile == Profile.gm2 && b >> 7 == 120) ? 1 : 0
        ch.drum = ch.rhythm != 0 ? localDrums + part : nil
        ch.drum?.pointee.reset(gm: profile == Profile.gm2)
        ch.cc[0] = xg && ch.rhythm != 0 ? 127 : (b < 128 && !xg ? b : 0)
        ch.cc[32] = b < 128 && xg ? b : 0
        if profile == Profile.gm2 {
            ch.cc[0] = ch.rhythm == 0 ? 121 : 120
            ch.cc[32] = b >> 7 == ch.cc[0] ? b & 127 : 0
        }
        ch.selection = Request(map: profile, kind: ch.rhythm != 0 ? Kind.drum : Kind.melodic,
                               msb: ch.cc[0], lsb: ch.cc[32], program: program).selection(Resolution.direct)
        channels[part] = ch
    }
}
