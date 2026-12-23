// SPDX-License-Identifier: MIT

extension Synth {
    func dataEntry(_ part: Int, _ cc: Int, _ value: Int,
                   _ changes: UnsafeMutablePointer<ControlChanges>? = nil) {
        let ch = channels + part
        let nrpn = ch.pointee.nrpn, msb = ch.pointee.paramMSB, lsb = ch.pointee.paramLSB
        if !ch.pointee.receive[nrpn ? .nonRegistered : .registered] { return }
        let profile = mode(part)
        if profile == Profile.mt32 && (nrpn || msb != 0 || lsb != 0 || cc != 6 || value > 24) { return }
        if !nrpn {
            if msb != 0 { return }
            let gs = Profile.isGS(profile)
            let delta = cc == 96 ? 1 : cc == 97 ? -1 : 0
            switch lsb {
            case 0:
                // GS and XG receivers specify pitch bend in whole semitones.
                // CC38 still reaches assigned part controls in controllers().
                let whole = gs || Profile.isXG(profile)
                if cc == 38 {
                    if whole { return }
                    ch.pointee.bendCents = min(value, 99)
                } else {
                    let limit = gs ? 24 : 127
                    if delta == 0 && value > limit { return }
                    let width = delta == 0 ? value : min(limit, max(0, ch.pointee.bendSemitones + delta))
                    ch.pointee.bendSemitones = width
                    // A snapshot from an earlier version may still have cents.
                    if whole { ch.pointee.bendCents = 0 }
                    if ch.pointee.xgPart { ch.pointee.vl.setUpper(width) }
                }
            case 1:
                let fine = ch.pointee.fine
                if delta != 0 { ch.pointee.fine = min(16_383, max(0, fine + delta)) }
                else { ch.pointee.fine = cc == 6 ? (value << 7) | (fine & 127) : (fine & ~127) | value }
            case 2:
                let range = gs ? 40...88 : 0...127
                if delta != 0 {
                    ch.pointee.coarse = min(range.upperBound, max(range.lowerBound, ch.pointee.coarse + delta))
                } else if cc == 6 {
                    guard range.contains(value) else { return }
                    ch.pointee.coarse = value
                }
            default: return
            }
            // Live tuning defers only RPN changes with no assigned or
            // custom data sources. A region with custom modulators
            // still asks Voice.update for a full generator pass.
            update(part, changes, changes == nil ? ControlChanges.all : ControlChanges.tuning)
            return
        }

        if cc != 6 { return }
        if profile == Profile.xg {
            if msb == 1 {
                if lsb == 34 {
                    ch.pointee.vl.depth = UInt8(value)
                    update(part)
                    return
                }
                let field = XGVoiceEQ.nrpnField(lsb)
                if field >= 0 {
                    if ch.pointee.drum == nil { voiceFilters.pointee.set(part, field, value) }
                    return
                }
            } else if ch.pointee.drum != nil && ch.pointee.rhythm >= 2 && (13...91).contains(lsb) {
                let field = XGVoiceEQ.nrpnField(msb)
                if field >= 0 {
                    voiceFilters.pointee.set(XGVoiceEQ.drum(ch.pointee.rhythm - 2, lsb), field, value)
                    return
                }
            }
        }
        if msb == 1 {
            let numbers = SIMD8<UInt8>(8, 9, 10, 32, 33, 99, 100, 102)
            for i in 0..<8 where numbers[i] == lsb {
                ch.pointee.modify[i] = Int8(value - 64)
                update(part)
                break
            }
        } else if let kit = ch.pointee.drum, (0x14...0x1f).contains(msb) {
            if Profile.isXG(mode(part)) && ch.pointee.rhythm < 2 { return }
            if !Profile.isXG(mode(part)) && (msb < 0x18 || msb == 0x19) { return }
            let parameters = SIMD16<UInt8>(11, 12, 13, 14, 0, 1, 2, 255, 4, 5, 6, 7, 0, 0, 0, 0)
            drumParameter(kit, lsb, Int(parameters[msb - 0x14]), value)
        }
    }

    // IDs 0..15 are the XG drum offsets. GS DT1 and NRPN share this path.
    func drumParameter(_ kit: Kit, _ note: Int, _ id: Int, _ value: Int, refresh: Bool = true) {
        var key = kit.pointee.keys[note]
        let offset = Int8(value - 64)
        switch id {
        case 0: key.coarse = offset
        case 1: key.fine = offset
        case 2: key.level = UInt8(value)
        case 3: key.group = UInt8(value)
        case 4: key.pan = UInt8(value)
        case 5: key.reverb = UInt8(value)
        case 6: key.chorus = UInt8(value)
        case 7: key.delay = UInt8(value)
        case 8: if value < 2 { key.single = value == 0 }
        case 9:
            if value < 2 {
                key.noteOff = value != 0
                if modules[0].profile == Profile.xg && DrumSetup.oneShot(note) {
                    if key.noteOff { kit.pointee.receiveOff |= 1 << note }
                    else { kit.pointee.receiveOff &= ~(1 << note) }
                }
            }
        case 10: if value < 2 { key.noteOn = value != 0 }
        case 11: key.cutoff = offset
        case 12: key.resonance = offset
        case 13: key.attack = offset
        case 14: key.decay = offset
        case 15: key.release = offset
        case 16:
            var base = note
            if let set = kit.pointee.tone.userSet { base = mapping.userKits[set, note].playBase(note) }
            key.coarse = Int8(value - base)
        case 0x60, 0x61:
            guard (-16...16).contains(offset) else { return }
            if id == 0x60 { key.velocityPitch = offset }
            else { key.velocityCutoff = offset }
        default: return
        }
        kit.pointee.invalidateKey(note)
        kit.pointee.keys[note] = key
        if !refresh { return }
        let slots = voices.slots
        for i in voices.indices where slots[i].region != nil && slots[i].key == note && slots[i].percussion {
            let ch = channels[slots[i].channel]
            if ch.drum == kit && ch.preset == slots[i].drumPreset &&
                slots[i].userSet == Int8(ch.tone.userSet ?? -1) {
                slots[i].drumKey = kit.pointee.settings(ch, note, slots[i].sampleMode)
                slots[i].update(ch, rate, initial: false)
            }
        }
    }
}
