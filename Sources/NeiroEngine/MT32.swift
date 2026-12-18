// SPDX-License-Identifier: MIT

extension Synth {
    func initMT32(_ part: Int) {
        // A receive-channel edit moves the input while preserving part slots.
        let slot = part % 16
        if !(1...9).contains(slot) {
            channels[part].input = 64 | (part & 16)
            channels[part].selection.map = UInt8(Profile.mt32)
            channels[part].selection.resolution = Resolution.silent
            return
        }
        let programs = SIMD16<UInt8>(0, 68, 48, 95, 78, 41, 3, 110, 122, 0, 0, 0, 0, 0, 0, 0)
        let pan = SIMD16<UInt8>(64, 64, 64, 64, 64, 28, 100, 0, 127, 64, 0, 0, 0, 0, 0, 0)
        channels[part].bendSemitones = 12
        channels[part].cc[10] = Int(pan[slot])
        channels[part].receive[.bankSelect] = false
        channels[part].receive[.nonRegistered] = false
        channels[part].receive[.polyPressure] = false
        channels[part].receive[.channelPressure] = false
        if slot == 9 {
            channels[part].receive[.programChange] = false
            channels[part].receive[.panCC] = false
        }
        choose(part, Int(programs[slot]))
    }

    func mt32Rhythm(_ ch: Channel, _ sampleKey: inout Int) -> Tone? {
        switch sampleKey {
        case 35...51, 54, 56, 60...73, 75...108: break
        default: return nil
        }
        if ch.selection.resolution != Resolution.fallback { return ch.preset }
        // GS SFX starts the corresponding effects two octaves lower.
        if sampleKey >= 76 {
            sampleKey -= 24
            return bank.find(128, 56)
        }
        if sampleKey == 35 { sampleKey = 36 }
        if sampleKey == 44 { sampleKey = 46 }
        return ch.preset
    }

    // Model 16h, Data Set 1. Device ID and checksum are already validated.
    mutating func mt32Message(_ port: Int, _ high: Int, _ mid: Int, _ low: Int, _ data: Payload) {
        let b = dual ? port : 0, profile = modules[b].profile
        if high == 0x7f {
            if preferred == Profile.auto || preferred == Profile.mt32 ||
                profile == Profile.auto || profile == Profile.mt32 {
                initialize(port, Profile.mt32, keepDefaults: false)
            }
            return
        }
        if profile != Profile.mt32 && profile != Profile.auto { return }
        guard high == 0x10, mid == 0, low + data.count <= 0x17 else { return }
        var supported = false
        for i in 0..<data.count {
            let a = low + i, v = data[i]
            if (a == 1 && v > 3) || ((a == 2 || a == 3) && v > 7) ||
                ((4...12).contains(a) && v > 32) || ((13...21).contains(a) && v > 16) ||
                (a == 22 && v > 100) { return }
            if a < 4 || a > 12 { supported = true }
        }
        if !supported { return }
        if profile == Profile.auto { initialize(port, Profile.mt32, keepDefaults: false) }
        var reverb = modules[b].effects.mtReverb
        for i in 0..<data.count {
            let a = low + i, v = data[i]
            switch a {
            case 0:
                modules[b].tuning = Float(v - 64) * (100 / 128)
                tune(port)
            case 1...3: reverb[a - 1] = UInt8(v)
            case 13...21:
                let part = port * 16 + a - 12, input = port * 16 + (v == 16 ? 64 : v)
                if channels[part].input != input {
                    setInput(part, input)
                    controllers(part, 121, 0)
                }
            case 22: modules[b].master = Float(v) / 100
            default: break // LA partial reservations have no SF2 equivalent.
            }
        }
        if reverb != modules[b].effects.mtReverb { modules[b].effects.setMTReverb(reverb) }
    }
}
