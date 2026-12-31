// SPDX-License-Identifier: MIT

struct Payload {
    let bytes: UnsafePointer<UInt8>
    let count: Int

    subscript(_ index: Int) -> Int {
        precondition(index >= 0 && index < count)
        return Int(bytes[index])
    }

    var nibbles: Int {
        var n = 0
        for i in 0..<count {
            if self[i] > 15 { return -1 }
            n = (n << 4) | self[i]
        }
        return n
    }
}

private extension Channel {
    mutating func receiveSwitch(_ index: Int, _ value: Int) {
        if value <= 1, let control = Receive(rawValue: index), control != .count {
            receive[control] = value != 0
        }
    }

    mutating func setPan(_ value: Int) {
        randomPan = value == 0
        cc[10] = value == 0 ? 64 : value
    }
}

func blockPart(_ block: Int) -> Int {
    // In GS, block zero is the tenth part. Blocks 1..9 precede it.
    block == 0 ? 9 : block <= 9 ? block - 1 : block
}

extension Synth {
    mutating func systemExclusive(_ port: Int) {
        systemExclusive(port, Payload(bytes: UnsafePointer(streams[port].sysex), count: streams[port].length))
    }

    mutating func systemExclusive(_ port: Int, _ s: Payload) {
        let n = s.count, id = 0x10 + device
        if n < 4 { return }
        let bus = dual ? port : 0, profile = modules[bus].profile
        if s[0] == 0x7e || s[0] == 0x7f {
            // MU80/MU100 accept 0xxxnnnn as well as the broadcast ID
            // for Master Volume and GM System On. Native Yamaha and
            // Roland messages have separate addressing rules below.
            let addressed = s[1] == 0x7f || s[1] == id
            let xgAddress = profile == Profile.xg && s[1] & 15 == device
            if !addressed && !xgAddress { return }
            if s[0] == 0x7e && n == 4 && s[2] == 9 && (s[3] == 1 || (addressed && s[3] == 3)) {
                if s[3] == 1 && profile == Profile.xg && !mu.receiveSystemOn { return }
                if s[3] == 1 && !dual && (Profile.isLite(profile) || preferred == Profile.xg) {
                    // A host explicitly emulating an XG instrument keeps
                    // XG defaults on GM System On. Automatic detection
                    // still follows the incoming mode change.
                    let target = Profile.isLite(profile) ? profile : Profile.xg
                    resetXG(port, target, preserveTuning: true)
                } else {
                    initialize(port, s[3] == 1 ? Profile.gm : Profile.gm2, keepDefaults: true)
                }
            } else if s[0] == 0x7e && n == 4 && s[2] == 9 && s[3] == 2 &&
                        (profile == Profile.gm || profile == Profile.gm2) {
                // Leaving GM restores the host's non-GM profile, or the
                // corresponding GS group in dual mode.
                let defaultGM = preferred == Profile.gm || preferred == Profile.gm2
                let target = dual ? gsProfile : (defaultGM ? Profile.auto : preferred)
                initialize(port, target, keepDefaults: true)
            } else if s[0] == 0x7f && n == 6 && s[2] == 4 && s[3] == 1 {
                // The GS maps on SC-88/88Pro and the MU series use
                // the MSB as their 7-bit Master Volume parameter.
                let coarse = Profile.isXG(profile) || (Profile.map55...Profile.pro).contains(profile)
                modules[bus].master = coarse ? Float(s[5]) / 127 : Float((s[5] << 7) | s[4]) / 16_383
            }
            return
        }
        // Yamaha MIDI Master Tuning. The final checksum is ignored.
        // The PSR keyboards also ignore the device nibble.
        if n == 9 && s[0] == 0x43 && s[1] & 0x70 == 0x10 && s[2] == 0x27 &&
            s[3] == 0x30 && s[4] == 0 && s[5] == 0 && Profile.isXG(profile) {
            let value = UInt8(((s[6] & 15) << 4) | (s[7] & 15))
            if profile == Profile.xg {
                if s[1] != id || s[6] > 15 || s[7] > 15 { return }
                modules[bus].midiTuning = value
            }
            modules[bus].tuning = Self.midiCents(value)
            tune(port)
            return
        }
        if s[0] == 0x43 && s[1] == device && (s[2] == 0x4c || s[2] == 0x49 || s[2] == 0x57) {
            if !dual && profile == Profile.xg { xgBulk(port, s) }
            return
        }
        if s[1] != id { return }
        if s[0] == 0x41 && (s[2] == 0x42 || s[2] == 0x16) && s[3] == 0x12 &&
            n >= 9 && n <= (s[2] == 0x42 ? 136 : 264) {
            var sum = 0
            for i in 4..<n { sum += s[i] }
            if sum & 127 != 0 { return }
            let data = Payload(bytes: s.bytes + 7, count: n - 8)
            if s[2] == 0x16 { mt32Message(port, s[4], s[5], s[6], data) }
            else { gsMessage(port, s[4], s[5], s[6], data) }
        } else if s[0] == 0x43 && s[2] == 0x57 && n >= 7 {
            guard !dual && profile == Profile.xg else { return }
            if s[3] == 0 && s[4] == 0 && n == 7 {
                vlParameter(s[5], s[6])
            } else if s[3] == 8 && s[4] < 16 && n <= 18 {
                let data = Payload(bytes: s.bytes + 6, count: n - 6)
                if s[5] >= 0x70 { vlBendAndDepth(s[5], data) }
                else { vlPartPitch(s[5], data) }
            } else if s[3] == 9 && s[4] == 0 && n <= 10 {
                vlKeyScaling(s[5], Payload(bytes: s.bytes + 6, count: n - 6))
            }
        } else if s[0] == 0x43 && s[2] == 0x49 && n == 7 && s[3] == 0 && s[4] == 0 {
            if !dual && profile == Profile.xg { muParameter(s[5], s[6]) }
        } else if s[0] == 0x43 && s[2] == 0x4c && n >= 7 {
            xgMessage(port, s[3], s[4], s[5], Payload(bytes: s.bytes + 6, count: n - 6))
        }
    }

    private mutating func gsMessage(_ port: Int, _ high: Int, _ mid: Int, _ low: Int, _ data: Payload) {
        let value = data[0], length = data.count
        if high == 0 {
            if length != 1 || value > 1 { return }
            if mid == 0 && low == 0x7f {
                dual = value != 0
                initialize(0, gsProfile, keepDefaults: true)
                if dual { initialize(1, gsProfile, keepDefaults: true) }
            } else if mid == 1 && low < 32 && mode(low) != Profile.mt32 {
                let part = (low & 16) + blockPart(low & 15)
                setInput(part, (channels[part].input & ~16) | (value << 4))
            }
            return
        }
        if high == 0x20 || high == 0x21 {
            guard Profile.canUseGSEQ(modules[dual ? port : 0].profile) else { return }
            if high == 0x20 { gsUserInstrument(mid, low, data) }
            else { gsUserKit(mid, low, data) }
            return
        }
        if high == 0x22 {
            let profile = modules[dual ? port : 0].profile
            if profile == Profile.pro || profile == Profile.auto { userEffects.receive(mid, low, data) }
            return
        }
        // 40/41 address the receiving port, 50/51 the opposite group.
        var port = port, high = high
        if high == 0x50 || high == 0x51 { port ^= 1; high -= 0x10 }
        if high != 0x40 && high != 0x41 { return }
        let b = dual ? port : 0
        if high == 0x40 && mid == 0 && low == 0x7f && length == 1 && value == 0 {
            initialize(port, gsProfile, keepDefaults: true)
            return
        }
        if Profile.isXG(modules[b].profile) || modules[b].profile == Profile.mt32 { return }
        if high == 0x41 {
            if mid >= 0x20 || length != 1 { return }
            let offsets = SIMD16<UInt8>(255, 16, 2, 3, 4, 5, 6, 9, 10, 7, 0, 0, 0, 0, 0, 0)
            if mid & 15 < 10 {
                drumParameter(sharedDrums + (port * 2 + (mid >> 4)), low, Int(offsets[mid & 15]), value)
            }
            return
        }
        if mid == 0 {
            if low == 0 && length == 4 {
                let n = data.nibbles
                if (24...2024).contains(n) { modules[b].tuning = Float(n - 1024) * 0.1; tune(port) }
            } else if length == 1 {
                if low == 4 { modules[b].master = Float(value) / 127 }
                if low == 5 && (40...88).contains(value) { modules[b].transpose = value - 64; tune(port) }
                if low == 6 && value != 0 { modules[b].pan = Float(value - 64) / 63 }
            }
            return
        }
        if mid == 1 && low == 0x10 && (modules[b].profile == Profile.sc55 || modules[b].profile == Profile.auto) {
            voices.reserve.setGS(port, data)
            return
        }
        if mid == 1 && length == 1 {
            // The original SC-55 and double module mode have neither
            // pre-delay nor the separate GS delay return.
            let advanced = !dual && Profile.canUseGSEQ(modules[b].profile)
            if !advanced && (low == 0x37 || low >= 0x40) { return }
            if low == 0x36 && modules[b].profile != Profile.sc55 && modules[b].profile != Profile.auto { return }
            modules[b].effects.gsParameter(low, value)
            return
        }

        let gsEQ = !dual && Profile.canUseGSEQ(modules[b].profile)
        if mid == 2 {
            if gsEQ && length == 1 { modules[b].effects.eq.gsParameter(low, value) }
            return
        }

        // In mode 2 only group A has an insertion processor.
        let pro = b == 0 && (modules[b].profile == Profile.pro || modules[b].profile == Profile.auto)
        if mid == 3 {
            if pro {
                modules[b].effects.insertion.receive(low, data, dual: dual, users: userEffects)
                if !dual && modules[b].profile == Profile.auto {
                    modules[b].effects.settings.delayEnabled = modules[b].effects.insertion.settings.program != 0
                }
            }
            return
        }
        let part = port * 16 + blockPart(mid & 15), ch = channels + part
        if mid >> 4 == 4 && length == 1 {
            if low == 0x20 && gsEQ {
                modules[b].effects.eq.setPart(part, value)
            } else if low == 0x22 && pro {
                modules[b].effects.insertion.assign(part, value)
            } else if low == 0 && value <= 3 {
                ch.pointee.cc[32] = value
                choose(part, ch.pointee.program)
            } else if low == 1 && (1...3).contains(value) {
                ch.pointee.mapZero = value
                if ch.pointee.cc[32] == 0 { choose(part, ch.pointee.program) }
            }
            return
        }
        let controls = modules[b].profile == Profile.auto || Profile.isGS(modules[b].profile)
        let legacy = modules[b].profile == Profile.sc55 || modules[b].profile == Profile.auto
        if mid >> 4 == 2 && controls && (length == 1 || legacy) {
            return gsControl(part, low, data)
        }
        if mid >> 4 != 1 { return }
        if low == 0 && length == 2 {
            ch.pointee.cc[0] = value
            choose(part, data[1])
            return
        }
        if low == 0x17 && length == 2 {
            let n = data.nibbles
            if !(8...248).contains(n) { return }
            ch.pointee.detuneHz = Float(n - 128) * 0.1
        } else if low == 0x1f && length == 2 && legacy {
            guard value <= 95 && data[1] <= 95 else { return }
            ch.pointee.gsControls.assign(true, value)
            ch.pointee.gsControls.assign(false, data[1])
        } else if low == 0x2a && length == 2 {
            ch.pointee.fine = value * 128 + data[1]
        } else if low == 0x40 && length == 12 {
            for i in 0..<12 { ch.pointee.scale[i] = Int8(data[i] - 64) }
        } else if length == 1 {
            switch low {
            case 0x02:
                if value <= 16 { setInput(part, (ch.pointee.input & 16) | (value == 16 ? 64 : value)) }
                return
            case 0x03...0x12: return ch.pointee.receiveSwitch(low - 3, value)
            case 0x13: if value <= 1 { ch.pointee.mono = value == 0 }; return
            case 0x14:
                switch value {
                case 0: ch.pointee.assignment = .single
                case 1: ch.pointee.assignment = controls ? .limited : .multi
                case 2: ch.pointee.assignment = .multi
                default: break
                }
                return
            case 0x15: return setRhythm(part, value)
            case 0x16: if (40...88).contains(value) { ch.pointee.shift = value - 64 }
            case 0x19: ch.pointee.cc[7] = value
            case 0x1a: ch.pointee.velocityDepth = value; return
            case 0x1b: ch.pointee.velocityOffset = value; return
            case 0x1c: ch.pointee.setPan(value)
            case 0x1d: ch.pointee.lowKey = value; return
            case 0x1e: ch.pointee.highKey = value; return
            case 0x1f, 0x20:
                guard controls && value <= 95 else { return }
                ch.pointee.gsControls.assign(low == 0x1f, value)
            case 0x21: ch.pointee.cc[93] = value
            case 0x22: ch.pointee.cc[91] = value
            case 0x23: return ch.pointee.receiveSwitch(Receive.bankSelect.rawValue, value)
            case 0x24:
                ch.pointee.receiveSwitch(Receive.bankLSB.rawValue, value)
                if value == 0 { ch.pointee.cc[32] = 0 }
                return
            case 0x2c: if !dual { ch.pointee.cc[94] = value }
            case 0x30...0x37:
                ch.pointee.modify[Modify.gsIndex(low - 0x30)] = Int8(value - 64)
            default: return
            }
        } else { return }
        update(part)
    }

    private static func midiCents(_ value: UInt8) -> Float {
        Float(Int(value) - 128) * (200 / 256)
    }

    private mutating func resetXG(_ port: Int, _ target: Int, preserveTuning: Bool) {
        let reference = modules[0].midiTuning
        let cents = Profile.isLite(modules[0].profile) ? modules[0].tuning : Self.midiCents(reference)
        if !preserveTuning {
            mu = MUSettings()
            mapping.vlSlots = VLSlots()
        }
        var vl = channels[0].vlControls.system
        vl.systemOn()
        let keepEQ = target == Profile.xg && mu.lockEQ && modules[0].profile == Profile.xg
        let eq = modules[0].effects.eq.settings
        initialize(port, target, keepDefaults: true)
        if keepEQ { modules[0].effects.eq.restore(eq) }
        if preserveTuning && target == Profile.xg && vl != VLSystem() {
            for i in 0..<16 { channels[i].vlControls.system = vl }
        }
        if preserveTuning && cents != 0 {
            if target == Profile.xg { modules[0].midiTuning = reference }
            modules[0].tuning = cents
            tune(port)
        }
    }

    private mutating func xgMessage(_ port: Int, _ high: Int, _ mid: Int, _ low: Int, _ data: Payload) {
        let value = data[0], length = data.count
        if high == 0 && mid == 0 && (low == 0x7e || low == 0x7f) && length == 1 && value == 0 {
            if low == 0x7e && modules[0].profile == Profile.xg && !mu.receiveSystemOn { return }
            dual = false
            let active = modules[0].profile
            let target = Profile.isLite(preferred) ? preferred : (Profile.isLite(active) ? active : Profile.xg)
            resetXG(port, target, preserveTuning: low == 0x7e)
            return
        }
        if dual { return }
        if Profile.isLite(modules[0].profile) {
            if high == 2 && mid == 1 && length == 2 && (low == 0 || low == 0x20) {
                modules[0].effects.settings.liteEffect(low, value, data[1])
            }
            return
        }
        if modules[0].profile != Profile.xg { return }
        if high == 0 && mid == 0 {
            if low == 0 && length == 4 {
                let n = data.nibbles
                if (0...2047).contains(n) { modules[0].tuning = Float(n - 1024) * 0.1; tune(port) }
            } else if length == 1 {
                if low == 4 { modules[0].master = Float(value) / 127 }
                if low == 5 { modules[0].attenuation = Float(127 - value) / 127 }
                if low == 6 && (40...88).contains(value) { modules[0].transpose = value - 64; tune(port) }
                if low == 0x7d && value < 4 {
                    let scratches = sharedDrums[value].tone.extendedScratches
                    sharedDrums[value].resetKeys(xg: true, extendedScratches: scratches)
                    voiceFilters.pointee.reset(value)
                }
            }
            return
        }
        // 0x71 addresses a part's Note Filter, not a board serial.
        if high == 0x70 && length == 1 {
            if mid == 0 { assignVL(low, value) }
            if mid == 1 { assignSG(low, value) }
            return
        }
        if high == 9 && mid < 16 && length == 1 {
            if channels[mid].vlControls.set(low, value) { update(mid) }
            return
        }
        if high == 3 && mid <= 1 {
            modules[0].effects.xg.insert(mid, low, data, bulk: false)
            return
        }
        if high == 2 && mid == 0x40 && length == 1 {
            if !mu.lockEQ { modules[0].effects.eq.xgParameter(low, value) }
            return
        }
        if high == 2 && mid == 1 {
            let pair = xgEffectPair(low)
            if length == (pair ? 2 : 1) { modules[0].effects.xgParameter(low, pair ? value * 128 + data[1] : value) }
            return
        }
        if (0x30...0x33).contains(high) && length == 1 && low < 16 {
            drumParameter(sharedDrums + (high & 3), mid, low, value)
            return
        }
        if (0x30...0x33).contains(high) && length == 1 && (13...91).contains(mid) {
            if low == 0x60 || low == 0x61 {
                drumParameter(sharedDrums + (high & 3), mid, low, value)
                return
            }
            let field = XGVoiceEQ.drumField(low)
            if field >= 0 { voiceFilters.pointee.set(XGVoiceEQ.drum(high & 3, mid), field, value) }
            return
        }
        if high == 0x0a && mid < 32 && low == 0x20 && length == 1 {
            voiceFilters.pointee.set(mid, 4, value)
            return
        }
        if high != 8 || mid >= 32 { return }
        if low == 9 {
            if length != 2 || data.nibbles < 0 { return }
            channels[mid].detuneHz = Float(data.nibbles - 128) * 0.1
            update(mid)
        } else if length == 1 {
            xgPart(mid, low, value, refresh: true)
        }
    }

    mutating func xgPart(_ mid: Int, _ low: Int, _ value: Int, refresh: Bool) {
        let ch = channels + mid
        switch low {
        case 0: voices.reserve.setXG(mid, value); return
        case 1: ch.pointee.cc[0] = value; return
        case 2: ch.pointee.cc[32] = value; return
        case 3: return choose(mid, value, programChange: true)
        case 4: if value < 32 || value == 127 { setInput(mid, value) }; return
        case 5:
            if value < 2 && ch.pointee.mono != (value == 0) {
                voices.vlKeys[mid].clear()
                ch.pointee.mono = value == 0
            }
            return
        case 6:
            if value <= 2, let mode = Assignment(rawValue: value) { ch.pointee.assignment = mode }
            return
        case 7: return setRhythm(mid, value)
        case 8: if (40...88).contains(value) { ch.pointee.shift = value - 64 }
        case 0x0b: ch.pointee.cc[7] = value
        case 0x0c: ch.pointee.velocityDepth = value; return
        case 0x0d: ch.pointee.velocityOffset = value; return
        case 0x0e: ch.pointee.setPan(value)
        case 0x0f: ch.pointee.lowKey = value; return
        case 0x10: ch.pointee.highKey = value; return
        case 0x11: ch.pointee.dry = value
        case 0x12: ch.pointee.cc[93] = value
        case 0x13: ch.pointee.cc[91] = value
        case 0x14: ch.pointee.cc[94] = value
        case 0x15...0x1c: ch.pointee.modify[low - 0x15] = Int8(value - 64)
        case 0x23:
            guard (40...88).contains(value) else { return }
            ch.pointee.bendSemitones = value - 64
            ch.pointee.bendCents = 0
            ch.pointee.vl.setUpper(value - 64)
        case 0x1d...0x22, 0x24...0x28, 0x4d...0x66:
            ch.pointee.xgControls.set(XGControls.index(low), value)
        case 0x30...0x40: return ch.pointee.receiveSwitch(low - 0x30, value)
        case 0x41...0x4c:
            ch.pointee.scale[low - 0x41] = Int8(value - 64)
            ch.pointee.vlTuning.scale[low - 0x41] = Int8(value - 64)
        case 0x67: if value <= 1 { ch.pointee.cc[65] = value * 127 }; return
        case 0x68: ch.pointee.cc[5] = value; return
        case 0x69...0x6c:
            ch.pointee.xgPitch.data[low - 0x69] = UInt8(value)
            ch.pointee.vlTuning.pitch.data[low - 0x69] = UInt8(value)
            return
        case 0x6d: ch.pointee.lowVelocity = value; return
        case 0x6e: ch.pointee.highVelocity = value; return
        case 0x70:
            guard (40...88).contains(value) else { return }
            ch.pointee.vl.lower = UInt8(value)
        case 0x71: ch.pointee.vl.depth = UInt8(value)
        case 0x72, 0x73: voiceFilters.pointee.set(mid, low - 0x72, value); return
        case 0x76, 0x77: voiceFilters.pointee.set(mid, low - 0x74, value); return
        default: return
        }
        if refresh { update(mid) }
    }
}
