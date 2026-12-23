// SPDX-License-Identifier: MIT

private extension Channel {
    func allows(_ control: Int) -> Bool {
        if control >= 120 { return true }
        if !receive[.controlChange] { return false }
        switch control {
        case 0: return receive[.bankSelect]
        case 32: return receive[.bankSelect] && receive[.bankLSB]
        case 1: return receive[.modWheel]
        case 5, 65: return receive[.portamento]
        case 84: return xgPart || receive[.portamento]
        case 7: return receive[.volumeCC]
        case 10: return receive[.panCC]
        case 11: return receive[.expressionCC]
        case 64: return receive[.holdPedal]
        case 66: return receive[.sostenutoPedal]
        case 67: return receive[.softPedal]
        case 98, 99: return receive[.nonRegistered]
        case 100, 101: return receive[.registered]
        default: return true
        }
    }

    mutating func resetControllers() {
        let previous = cc
        cc = Channel().cc
        cc[0] = previous[0]
        // MU100 §1.3.2 and SC-88Pro p. 192 reset the portamento
        // switch. Portamento Time is a separate, retained parameter.
        if xgPart || gsPart { cc[5] = previous[5] }
        cc[7] = previous[7]
        cc[10] = previous[10]
        cc[32] = previous[32]
        for i in 71...74 { cc[i] = previous[i] }
        cc[91] = previous[91]
        cc[93] = previous[93]
        cc[94] = previous[94]
        paramMSB = 127
        paramLSB = 127
        nrpn = false
        portamentoSource = -1
        vlControls.zeroes = 0
        pressure = MIDIValues()
        aftertouch = 0
        bend = 8192
    }
}

extension Synth {
    func resetControllers(_ part: Int) {
        let ch = channels + part
        ch.pointee.resetControllers()
        if modules[0].effects.insertion.controlled && (!dual || ch.pointee.input < 16) {
            modules[0].effects.insertion.resetControls(part, ch)
        }
    }

    mutating func controllers(_ part: Int, _ cc: Int, _ value: Int,
                              _ changes: UnsafeMutablePointer<ControlChanges>? = nil) {
        let ch = channels + part
        let old = ch.pointee.cc[cc]
        ch.pointee.cc[cc] = value
        if (cc == 2 || cc == 4 || cc == 13) && part < 16 && ch.pointee.xgPart {
            ch.pointee.vlControls.receive(cc, value)
        }
        let slots = voices.slots
        // Bank, data-entry and portamento controllers can also be the
        // source of XG AC1/AC2 or GS CC1/CC2. Refresh held notes too.
        let assigned = ch.pointee.assignable(cc)
        if assigned {
            switch cc {
            case 0, 5, 6, 32, 38, 65, 84: update(part, changes)
            default: break
            }
        }
        switch cc {
        case 0, 32: return // Latched by the next Program Change.
        case 64, 66:
            // Default SF2 routes do not read the pedals. Visit each
            // gate once and keep the control tick on a moving voice.
            // A pedal assignment, VL or a custom SF2 route still needs
            // the full update, including previously latched controllers.
            voices.forPart(part) { v in
                // MU100 §1.2.10. A VL sound ignores the pedal even
                // if the part has since selected an ordinary instrument.
                if cc == 66 && old < 64 && value >= 64 && v.pointee.pressed && !v.pointee.vl {
                    v.pointee.sostenuto = true
                }
                if cc == 66 && value < 64 { v.pointee.sostenuto = false }
                if !v.pointee.pressed && !v.pointee.sostenuto && ch.pointee.cc[64] < 64 {
                    v.pointee.off(ch.pointee, rate)
                }
                if changes == nil {
                    if assigned || v.pointee.vl || !v.pointee.region!.pointee.modulators.isEmpty {
                        v.pointee.update(ch.pointee, rate, initial: false)
                    } else if !v.pointee.steady {
                        v.pointee.dirtied = true
                    }
                }
            }
            if changes != nil { update(part, changes) }
            return
        case 5, 65: return
        case 84:
            // MU100, MIDI Data Format 1.2.16. CC84 is independent of
            // the portamento receive switch and has no effect on VL.
            if ch.pointee.usesVL { return }
            ch.pointee.portamentoSource = value
            return
        case 98...101:
            let nrpn = cc < 100
            if ch.pointee.nrpn != nrpn {
                ch.pointee.paramMSB = 127
                ch.pointee.paramLSB = 127
            }
            ch.pointee.nrpn = nrpn
            if cc & 1 != 0 { ch.pointee.paramMSB = value }
            else { ch.pointee.paramLSB = value }
            return
        case 6, 38, 96, 97:
            dataEntry(part, cc, value, changes)
            return
        case 2, 4, 13:
            // No default SF2 route reads breath, foot or CC13. Preserve
            // the control tick, including an explicit zero on a VL part.
            // Custom modulators and part controls still rebuild the zone.
            update(part, changes, ControlChanges.auxiliary)
            return
        case 10:
            ch.pointee.randomPan = false
            update(part, changes, ControlChanges.pan)
            return
        case 91, 93, 94:
            update(part, changes, ControlChanges.sends)
            return
        case 67:
            update(part, changes, ControlChanges.tone | ControlChanges.level)
            return
        case 71...74:
            if Profile.isXG(mode(part)) {
                let target: Modify = switch cc {
                case 71: .resonance
                case 72: .releaseTime
                case 73: .attackTime
                default: .brightness
                }
                ch.pointee[target] = value - 64
            }
            if cc == 71 || cc == 74 {
                update(part, changes, ControlChanges.tone)
                return
            }
        case 126, 127:
            // XG 1.35 p.15, SC-88 p.127 and SC-88Pro p.192 clear
            // sound immediately. The original SC-55 p.76 observes
            // the pedals. XGlite has already translated both to CC120.
            let profile = mode(part)
            if cc == 127 || profile != Profile.xg || value <= 16 {
                ch.pointee.mono = cc == 126
            }
            if profile != Profile.xg && !(Profile.map55...Profile.pro).contains(profile) {
                release(part, ignorePedals: false)
                return
            }
            fallthrough
        case 120:
            voices.vlKeys[part].clear()
            // An idle part changing its mode must not reset another
            // part's reverb tail or the phase of a shared effect. Keep
            // explicit All Sound Off available even between notes.
            var clear = cc == 120
            voices.forPart(part) { v in
                v.pointee.region = nil
                clear = true
            }
            if !clear { return }
            voices.trim()
            let b = bus(part)
            for i in voices.indices where slots[i].region != nil && bus(slots[i].channel) == b { return }
            modules[b].effects.clear()
            return
        case 121:
            resetControllers(part)
            voices.forPart(part) { v in
                v.pointee.sostenuto = false
                if !v.pointee.pressed { v.pointee.off(ch.pointee, rate) }
            }
        case 123...125:
            release(part, ignorePedals: false)
            return
        default: break
        }
        update(part, changes)
    }

    mutating func message(_ port: Int, _ status: Int, _ a: Int, _ b: Int,
                          _ changes: UnsafeMutablePointer<ControlChanges>? = nil) {
        let input = (port << 4) | (status & 15)
        // Ascending part order also preserves voice stealing and mixing.
        var targets = receivers[input]
        while targets != 0 {
            let part = targets.trailingZeroBitCount
            targets &= targets &- 1
            let ch = channels + part
            switch status & 0xf0 {
            case 0x80, 0x90:
                if !ch.pointee.receive[.notes] { continue }
                if status & 0x10 != 0 && b != 0 { noteOn(part, a, b) }
                else { noteOff(part, a) }
            case 0xa0:
                if Profile.isXG(mode(part)) && ch.pointee.drum != nil { continue }
                if ch.pointee.receive[.polyPressure] {
                    ch.pointee.pressure[a] = b
                    update(part, changes)
                }
            case 0xb0:
                if !ch.pointee.allows(a) {
                    // Even when GM ignores an NRPN, the following Data
                    // Entry must not edit the previously selected RPN.
                    if (a == 98 || a == 99) && mode(part) == Profile.gm && ch.pointee.receive[.controlChange] {
                        ch.pointee.paramMSB = 127
                        ch.pointee.paramLSB = 127
                    }
                    continue
                }
                if a < 96 && modules[0].effects.insertion.controlled && (!dual || input < 16) {
                    modules[0].effects.insertion.control(part, a, b)
                }
                // These controls are common to all profiles. Use fixed
                // indices so a continuous stream only touches one byte,
                // and keep AC1/2 and custom SF2 routes in Voice.update.
                switch a {
                case 1:
                    ch.pointee.cc[1] = b
                    update(part, changes, ControlChanges.vibrato)
                    continue
                case 7:
                    ch.pointee.cc[7] = b
                    update(part, changes, ControlChanges.level)
                    continue
                case 11:
                    ch.pointee.cc[11] = b
                    update(part, changes, ControlChanges.level)
                    continue
                default: break
                }
                let profile = mode(part)
                if profile == Profile.mt32 && a < 120 && a != 6 && a != 10 && a != 64 && a != 100 && a != 101 {
                    continue
                }
                if Profile.isLite(profile) {
                    if !XGLite.controller(a) { continue }
                    // The portable-keyboard chart specifies All Sound Off for
                    // CC126/127. It does not switch the channel to mono.
                    controllers(part, a >= 126 ? 120 : a, b, changes)
                    continue
                }
                if profile == Profile.xg {
                    // MU100 §§1.2.3, 1.2.9 and 1.2.19. Test reception
                    // before storing the CC. A later change of part mode
                    // or effect routing must not expose an earlier edit.
                    if ch.pointee.drum != nil && (a == 5 || a == 65 || a == 67 || a == 84) { continue }
                    if a == 94 && !modules[0].effects.xg.variation.system { continue }
                    if a == 0 || a == 32 {
                        if !mu.receiveBank { continue }
                        // XG 1.35 p. 6. A protected drum part can still
                        // switch between the SFX and rhythm kits. Direct
                        // Multi Part edits do not go through this filter.
                        if part % 16 == 9 && ch.pointee.rhythm != 0 && (a == 32 || b < 126) { continue }
                    }
                }
                controllers(part, a, b, changes)
            case 0xc0:
                if ch.pointee.receive[.programChange] { choose(part, a, programChange: true) }
            case 0xd0:
                if ch.pointee.receive[.channelPressure] {
                    ch.pointee.aftertouch = a
                    if modules[0].effects.insertion.controlled && (!dual || input < 16) {
                        modules[0].effects.insertion.control(part, 0x60, a)
                    }
                    update(part, changes, ControlChanges.vibrato)
                }
            case 0xe0:
                if ch.pointee.receive[.pitch] {
                    ch.pointee.bend = a | (b << 7)
                    if modules[0].effects.insertion.controlled && (!dual || input < 16) {
                        modules[0].effects.insertion.control(part, 0x61, ch.pointee.bend)
                    }
                    update(part, changes, ControlChanges.pitch)
                }
            default: break
            }
        }
    }

    mutating func write(_ port: Int, _ byte: UInt8) {
        sensing.receive(port, byte)
        let s = streams + port
        if byte >= 0xf8 {
            if byte == 0xff && !Profile.isLite(modules[dual ? port : 0].profile) { reset() }
            return // Realtime bytes may interrupt a channel message or SysEx.
        }
        if byte & 0x80 != 0 {
            if byte == 0xf7 && s.pointee.exclusive && !s.pointee.overflow { systemExclusive(port) }
            s.pointee.running = byte < 0xf0 ? Int(byte) : 0
            s.pointee.exclusive = byte == 0xf0
            s.pointee.pending = false
            s.pointee.overflow = false
            s.pointee.length = 0
            return
        }
        if s.pointee.exclusive {
            if s.pointee.overflow { return }
            if s.pointee.length < MIDIStream.capacity {
                s.pointee.sysex[s.pointee.length] = byte
                s.pointee.length += 1
            } else { s.pointee.overflow = true }
        } else if s.pointee.running != 0 {
            let single = s.pointee.running & 0xe0 == 0xc0
            if single || s.pointee.pending {
                message(port, s.pointee.running, single ? Int(byte) : s.pointee.first, single ? 0 : Int(byte))
                s.pointee.pending = false
            } else {
                s.pointee.first = Int(byte)
                s.pointee.pending = true
            }
        }
    }
}
