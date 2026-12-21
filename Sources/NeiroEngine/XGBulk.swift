// SPDX-License-Identifier: MIT

// Yamaha MU100 Sound List, MIDI data format §2.2.1 and tables 1-2,
// 1-4 through 1-6, 1-8 and 1-11. Addresses refer to payload bytes. A bulk
// message starts at the beginning of one block and carries its exact size.
func xgEffectPair(_ low: Int) -> Bool {
    low == 0 || low == 0x20 || ((0x40...0x54).contains(low) && low & 1 == 0)
}

extension Synth {
    mutating func xgBulk(_ port: Int, _ s: Payload) {
        // Manufacturer, device and model have already been checked.
        guard s.count >= 10 else { return }
        let count = (s[3] << 7) | s[4]
        guard count == s.count - 9, count <= 512 else { return }
        var sum = 0
        for i in 3..<s.count { sum += s[i] }
        guard sum & 127 == 0 else { return }
        let high = s[5], mid = s[6], low = s[7]
        let data = Payload(bytes: s.bytes + 8, count: count)
        if s[2] == 0x57 {
            if high == 0x40 && mid == 0 { vlInternalVoice(low, data) }
            if high == 8 && mid < 16 && low == 0x30 && count == 0x3f { vlPartPitch(low, data) }
            if high == 8 && mid < 16 && low == 0x70 && count == 4 {
                // Bass and treble are separate from the part EQ in model 4Ch.
                vlBendAndDepth(low, Payload(bytes: data.bytes, count: 2))
            }
            if high == 9 && mid == 0 && low == 0x17 && count == 6 {
                // The last two bytes are source pointers on a VL70-m
                // and reserved on a PLG100-VL. Leave preset selection alone.
                vlKeyScaling(low, Payload(bytes: data.bytes, count: 4))
            }
            return
        }
        if s[2] == 0x49 {
            if high == 0 && mid == 0 { muBulk(low, data) }
            return
        }
        switch (high, mid, low, count) {
        case (0, 0, 0, 7):
            let pitch = Payload(bytes: data.bytes, count: 4).nibbles
            guard (0...2047).contains(pitch), (40...88).contains(data[6]) else { return }
            modules[0].tuning = Float(pitch - 1024) * 0.1
            modules[0].master = Float(data[4]) / 127
            modules[0].attenuation = Float(127 - data[5]) / 127
            modules[0].transpose = data[6] - 64
            tune(port)
        case (2, 1, 0, 14), (2, 1, 0x10, 6), (2, 1, 0x20, 15), (2, 1, 0x30, 6),
             (2, 1, 0x40, 33), (2, 1, 0x70, 6):
            if low == 0x40 && (data[0x1a] > 1 || !XGProgram.validPart(data[0x1b])) { return }
            var i = 0
            while i < count {
                let pair = xgEffectPair(low + i)
                let value = pair ? data[i] * 128 + data[i + 1] : data[i]
                modules[0].effects.xgParameter(low + i, value)
                i += pair ? 2 : 1
            }
        case (3, 0...1, 0, 18), (3, 0...1, 0x20, 6), (3, 0...1, 0x30, 20):
            modules[0].effects.xg.insert(mid, low, data, bulk: true)
        case (2, 0x40, 0, 21):
            if mu.lockEQ { return }
            var next = EQSettings()
            for i in 0..<21 where i != 8 && i != 12 && i != 16 {
                guard EQSettings.validXG(i, data[i]) else { return }
                next.xg[i] = UInt8(data[i])
            }
            // The dump includes the actual band settings after the preset.
            if next != modules[0].effects.eq.settings { modules[0].effects.eq.restore(next) }
        case (8, 0...31, 0, 0x29):
            guard data[4] < 32 || data[4] == 127, data[5] <= 1, data[6] <= 2, data[7] <= 5,
                  (40...88).contains(data[8]), data[9] <= 15, data[10] <= 15,
                  (40...88).contains(data[0x1d]), (40...88).contains(data[0x23]),
                  voices.reserve.setXG(mid, data[0]) else { return }
            // Select once, with the requested part mode already in effect.
            // A separate mode change would overwrite the bank and program.
            channels[mid].rhythm = data[7]
            channels[mid].detuneHz = Float((data[9] << 4) + data[10] - 128) * 0.1
            for i in 1..<count where i != 7 && i != 9 && i != 10 {
                xgPart(mid, i, data[i], refresh: false)
            }
            update(mid)
        case (8, 0...31, 0x30, 0x3f):
            for i in 0...16 where data[i] > 1 { return }
            for address in 0x4d...0x66 {
                guard XGControls.valid(XGControls.index(address), data[address - low]) else { return }
            }
            guard data[0x67 - 0x30] <= 1 else { return }
            for i in 0..<count { xgPart(mid, i + low, data[i], refresh: false) }
            update(mid)
        case (8, 0...31, 0x70, 4):
            // MU100 reserves the first two bytes. Only a valid VL
            // low bend value identifies a complete PLG100-VL block.
            if (40...88).contains(data[0]) {
                channels[mid].vl.lower = UInt8(data[0])
                channels[mid].vl.depth = UInt8(data[1])
                update(mid)
            }
            var eq = voiceFilters.pointee.settings[mid]
            eq.low = UInt8(data[2])
            eq.high = UInt8(data[3])
            voiceFilters.pointee.replace(mid, eq)
        case (8, 0...31, 0x74, 12):
            guard XGVoiceEQ.valid(2, data[2]), XGVoiceEQ.valid(3, data[3]) else { return }
            var eq = voiceFilters.pointee.settings[mid]
            eq.bass = UInt8(data[2])
            eq.treble = UInt8(data[3])
            voiceFilters.pointee.replace(mid, eq)
        case (9, 0...15, 0, 0x17):
            // PLG100-VL table 5. This block ends before the native
            // voice scaling parameters. Validate all ten pairs before
            // replacing any of the controls on an audible part.
            guard data[0] <= 1 else { return }
            var changes = channels[mid].vlControls
            for i in 3..<count {
                guard changes.set(i, data[i]) else { return }
            }
            channels[mid].vlControls = changes
            update(mid)
        case (0x0a, 0...31, 0x20, 2):
            voiceFilters.pointee.set(mid, 4, data[0])
        case (0x30...0x33, 13...91, 0x20, 14):
            guard XGVoiceEQ.valid(2, data[4]), XGVoiceEQ.valid(3, data[5]) else { return }
            let index = XGVoiceEQ.drum(high & 3, mid)
            var eq = voiceFilters.pointee.settings[index]
            eq.low = UInt8(data[0])
            eq.high = UInt8(data[1])
            eq.bass = UInt8(data[4])
            eq.treble = UInt8(data[5])
            voiceFilters.pointee.replace(index, eq)
        case (0x30...0x33, 13...91, 0x50, 2):
            voiceFilters.pointee.set(XGVoiceEQ.drum(high & 3, mid), 4, data[0])
        case (0x30...0x33, 13...91, 0x60, 2):
            guard (48...80).contains(data[0]), (48...80).contains(data[1]) else { return }
            let kit = sharedDrums + (high & 3)
            drumParameter(kit, mid, 0x60, data[0], refresh: false)
            drumParameter(kit, mid, 0x61, data[1])
        case (0x30...0x33, 13...91, 0, 16):
            guard data[8] <= 1, data[9] <= 1, data[10] <= 1 else { return }
            for i in 0..<16 {
                drumParameter(sharedDrums + (high & 3), mid, i, data[i], refresh: i == 15)
            }
        default: break
        }
    }
}
