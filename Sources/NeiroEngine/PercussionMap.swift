// SPDX-License-Identifier: MIT

// Compare all keys at load time. A range covering several notes is
// not enough evidence of a drum layout, even if it fills every slot.
extension Preset {
    var discreteKitKeys: UInt128 {
        var keys: UInt128 = 0
        for r in regions where r.highVelocity > 0 {
            guard r.lowKey == r.highKey else { return 0 }
            keys |= 1 << r.lowKey
        }
        return keys
    }
}

// The flat SF2 locations are conventions, not Yamaha MIDI addresses.
// Match complete key sets as well as the names. Keep this evidence when
// preparing a subset. Imported banks are classified after the merge.
struct FlatXGKits {
    let standard2: Bool
    let first, second: UInt128

    init(_ presets: UnsafeBufferPointer<Preset>) {
        if let kit = Bank.find(128, 1, in: presets)?.pointee, kit.normalizedLabel == "standardkit2" {
            standard2 = kit.discreteKitKeys == PercussionMap.standardXGKeys
        } else {
            standard2 = false
        }
        first = Self.keys(98, "soundeffects1", .liteEffects1, presets)
        second = Self.keys(99, "soundeffects2", .liteEffects2, presets)
    }

    // PSR-E373/E473 effect keys. The first kit sometimes includes
    // the extra MU100 voice at 90, which is not part of XGlite.
    private static func keys(_ pc: Int, _ name: String, _ route: PercussionMap,
                             _ presets: UnsafeBufferPointer<Preset>) -> UInt128 {
        guard let p = Bank.find(128, pc, in: presets)?.pointee, p.normalizedLabel == name else { return 0 }
        var expected: UInt128 = 0
        for k in 36...91 where route.effectProgram(k) != nil { expected |= 1 << k }
        let present = p.discreteKitKeys
        if present == expected || (pc == 98 && present == (expected | (1 << 90))) { return present }
        return 0
    }
}

// A mapping belongs to the selected part, never to the shared SoundFont.
// Only the lookup key changes. MIDI releases, pressure and drum edits still
// address the original key. Rebuild this derived value on snapshot restore.
enum PercussionMap: UInt8 {
    case native, effects1, liteEffects1, effects2, liteEffects2, drums, xgDrums, partialStandard
    case gsShared, gsDance, sakura, gsUser
    case gm2Kit, gm2Substitute

    // MU100 Sound List pp. 74, 88, 105 and PSR-E373/E473 kit lists.
    // Kit notes follow MSB 64 programs with two offsets. MU100 places
    // Insects and Bacteria outside the first row, at notes 28 and 29.
    func effectProgram(_ n: Int) -> Int? {
        let pc: Int
        switch self {
        case .effects1 where n == 28 || n == 29: return n + 28
        case .effects1, .liteEffects1:
            guard (36...91).contains(n) else { return nil }
            pc = n - 36
        case .effects2, .liteEffects2:
            guard (36...88).contains(n) else { return nil }
            pc = n + 28
        default: return nil
        }
        let lite = self == .liteEffects1 || self == .liteEffects2
        let valid = lite ? XGLite.accepts(Profile.lite, Kind.sfx, pc) : Programs.effect(pc)
        return valid ? pc : nil
    }

    // SC-88Pro Owner's Manual, native SFX set. Some GS banks only
    // provide the middle part of the kit (keys 39 through 84).
    static func effectKey(_ pc: Int, _ keys: UInt128) -> Int? {
        let n: Int
        switch pc {
        case 0: n = 48
        case 1: n = keys & (1 << 33) != 0 ? 33 : 49
        case 2: n = keys & (1 << 35) != 0 ? 35 : 36
        case 3: n = 50
        case 4, 5: n = pc + 33
        case 16: n = 51
        case 32...34: n = pc + 47
        case 35, 36: n = pc + 48
        case 48, 49: n = pc + 28
        case 50: n = keys & (1 << 86) != 0 ? 86 : 78
        case 51: n = 85
        case 52: n = 87
        case 65...67: n = pc - 6
        case 68: n = keys & (1 << 31) != 0 ? 31 : 41
        case 69: n = 62
        case 70: n = 90
        case 80...86: n = pc - 17
        case 87: n = 71
        case 96...100: n = pc - 44
        case 101: n = 58
        case 112...114: n = pc - 39
        default: return nil
        }
        return keys & (1 << n) != 0 ? n : nil
    }

    // The GS SFX slot is also used for custom kits and melodic patches.
    // Require a matching label and discrete percussion zones spanning the
    // expected layout. This runs only while loading the original bank.
    static func effectsKeys(_ presets: UnsafeBufferPointer<Preset>) -> UInt128 {
        guard let tone = Bank.find(128, 56, in: presets) else { return 0 }
        let p = tone.pointee
        let name = p.normalizedLabel
        // AMEI RP-024 Appendix B. The GM2 Sound Effects kit shares
        // the GS slots 39...84. Require that complete discrete layout.
        if name == "soundeffects" {
            let keys = p.discreteKitKeys
            return keys == ((UInt128(1) << 85) - (1 << 39)) ? keys : 0
        }
        guard ["sfx", "sfxkit", "sfxset", "gssfx", "gssfxkit", "gssfxset"].contains(name) else {
            return 0
        }
        var keys: UInt128 = 0
        for region in p.regions where region.highVelocity > 0 {
            if region.lowKey == region.highKey { keys |= 1 << region.lowKey }
        }
        return [48, 51, 52, 59, 60, 63, 69, 73, 76, 79, 84].allSatisfy { keys & (1 << $0) != 0 } ? keys : 0
    }
}

extension PercussionMap {
    // A GM/GS kit with the XG extensions already present must keep its
    // own low keys. Require the named family, no low XG bank of keys,
    // discrete GS percussion slots and the basic drum voices. Never
    // guess based on the filename or the bank number alone.
    static func gsDrumKeys(_ preset: Preset) -> UInt128 {
        let family: String
        switch preset.program {
        case 0...7: family = "standard"
        case 8...15: family = "room"
        case 16...19: family = "power"
        case 24: family = "electronic"
        case 25: family = "tr808"
        case 32...36: family = "jazz"
        case 40...42: family = "brush"
        case 48: family = "orchestra"
        default: return 0
        }
        let label = preset.normalizedLabel
        guard label.hasPrefix(family) else { return 0 }
        var suffix = label.dropFirst(family.count)
        if suffix.hasPrefix("kit") { suffix = suffix.dropFirst(3) }
        guard suffix.isEmpty || (suffix.count == 1 && suffix.first!.isNumber) else { return 0 }
        var keys: UInt128 = 0, single: UInt128 = 0
        for r in preset.regions where r.highVelocity > 0 {
            keys |= (UInt128.max << r.lowKey) & (UInt128.max >> (127 - r.highKey))
            if r.lowKey == r.highKey { single |= 1 << r.lowKey }
        }
        guard keys & ((1 << 22) - 1) == 0, single >> 27 & 255 == 255,
              [35, 36, 37, 38, 40, 42, 46, 49, 81].allSatisfy({ keys & (1 << $0) != 0 }) else {
            return 0
        }
        return keys
    }
}

extension Preset {
    // A kit can supply XG voices without changing its native GS layout.
    var xgDrumSourceKeys: UInt128 { gsKit.gm2Range ? GSKitHints.gm2Keys : gsDrumKeys }
}

// MU100 Sound List pp. 101–103, MU80 Sound List p. 38, SC-88Pro
// Owner's Manual pp. 164 and 167. These are musical approximations.
// A hidden kit is used only when present in the current bank. Scanning
// the file records every such destination for independent preparation.
extension ToneMap {
    // Inspect alternate GS percussion sources at configuration time.
    // Limit the Ethnic kit to its documented, single-zone snap.
    static func ethnicSnap(_ bank: Bank) -> Tone? {
        guard let p = bank.find(128, 49) else { return nil }
        let label = p.pointee.normalizedLabel
        guard label == "ethnic" || label == "ethnickit" || label == "ethnicset" else { return nil }
        return p.pointee.regions.contains { $0.lowKey == 25 && $0.highKey == 25 && $0.highVelocity > 0 } ? p : nil
    }

    func xgAuxiliary(_ key: Int, _ sampleKey: inout Int) -> Tone? {
        if let standard, standard.pointee.gsDrumKeys & (1 << sampleKey) != 0 { return standard }
        if key == 19 {
            if let fingerSnap {
                sampleKey = fingerSnap.pointee.percussionKey
                return fingerSnap
            }
            if let ethnicSnap {
                sampleKey = 25
                return ethnicSnap
            }
        } else if bank.layout.gsKitKeys & (1 << (sampleKey - 1)) != 0, let kit = bank.find(128, 56) {
            sampleKey -= 1
            return kit
        } else if let beep {
            sampleKey = beep.pointee.percussionKey
            return beep
        }
        // Use the original snap or sequencer key on a full XG kit.
        sampleKey = key
        return flatStandard
    }

    func xgDrum(_ selected: Tone, _ sampleKey: inout Int) -> Tone? {
        let key = sampleKey, pc = selected.pointee.program
        // The GS high keys carry castanets and surdos. On an XG
        // standard kit those are lower notes, not extra keys at 85–87.
        guard (13...84).contains(key) else { return nil }
        let brush = (40...42).contains(pc)
        let electronic = pc == 24 || pc == 25
        var kit: Tone? = selected
        if pc == 48 && (15...18).contains(key) { kit = standard }
        switch key {
        case 13, 14: sampleKey += 73                       // surdos
        case 15...18: sampleKey += 12                     // high Q, slap, scratches
        case 19: sampleKey = 26                           // finger snap
        case 20, 21, 22: sampleKey += 12                  // clicks and bell
        case 23, 24: sampleKey -= 1                       // sequencer clicks
        case 28 where electronic:
            guard let reverse else { return nil }
            sampleKey = reverse.pointee.percussionKey
            return reverse
        case 25...28:
            if !brush { kit = brushes }
            sampleKey = key == 25 ? 38 : key == 27 ? 39 : 40
        case 29:
            // Prefer a real roll. For kits without one the voice repeats
            // the selected snare while its MIDI note is held.
            if selected.pointee.xgDrumSourceKeys & (1 << 25) != 0 {
                sampleKey = 25
            } else if let standard, standard.pointee.gsDrumKeys & (1 << 25) != 0 {
                kit = standard
                sampleKey = 25
            } else {
                sampleKey = brush ? 39 : 38
            }
        case 30: sampleKey = electronic ? 27 : 85         // high Q or castanets
        case 31: sampleKey = brush ? 39 : 38              // light snare
        case 32: sampleKey = 31                           // sticks
        case 33: sampleKey = 35                           // low kick
        case 34: sampleKey = 37                           // rim
        case 38 where brush: sampleKey = 39
        case 39 where brush || pc == 48: kit = standard    // hand clap
        case 40 where pc == 40: sampleKey = 38
        // Electro and Analog repeat the scratch pair at 78/79. The
        // same GS keys would play cuicas. Keep the XG input key for
        // tuning, groups and Note Off, just as for keys 17/18.
        case 78...79 where electronic: sampleKey -= 49
        case 41...53 where pc == 48:
            // An XG symphony kit has toms and cymbals where the GS
            // orchestral kit plays a chromatic row of timpani.
            switch key {
            case 41, 43, 45, 47, 48, 50: kit = jazz ?? standard
            case 49, 51: sampleKey = 59
            default: kit = standard
            }
        default: break
        }
        if let kit, kit.pointee.xgDrumSourceKeys & (1 << sampleKey) != 0 { return kit }
        if key == 19 || key == 23 || key == 24 { return xgAuxiliary(key, &sampleKey) }
        // Some electronic kits leave holes for the common percussion.
        if (35...84).contains(key), let standard, standard.pointee.gsDrumKeys & (1 << key) != 0 {
            sampleKey = key
            return standard
        }
        return nil
    }
}

// MU100 Sound List pp. 101–103 and the PSR-E373/E473 kit lists.
// Some combined banks omit the low percussion shared with Standard.
// An empty velocity interval on an existing key is not an absent key.
extension PercussionMap {
    static func xgKit(_ p: Preset) -> (standard: Bool, shared: UInt32) {
        let pc = p.program
        guard pc == 1 || (100...107).contains(pc) && p.label.xg else { return (false, 0) }
        let label = p.normalizedLabel
        let family: Bool = switch pc {
        case 1: ["standard", "standard01", "standard2", "standardkit2"].contains(label)
        case 100: label.contains("standard") || label.contains("std")
        case 101: label.contains("room")
        case 102: label.contains("rock")
        case 103: label.contains("electr")
        case 104: label.contains("analog")
        case 105: label.contains("jazz")
        case 106: label.contains("brush")
        default: label.contains("symph")
        }
        guard family else { return (false, 0) }
        var discrete: UInt128 = 0, covered: UInt32 = 0
        for r in p.regions where r.highVelocity != 0 {
            if r.lowKey == r.highKey { discrete |= 1 << r.lowKey }
            if r.lowKey < 29 {
                covered |= (UInt32.max << r.lowKey) & (UInt32.max >> (31 - min(31, r.highKey)))
            }
        }
        guard [35, 36, 38, 42, 46, 49, 81].allSatisfy({ discrete & (1 << $0) != 0 }) else {
            return (false, 0)
        }
        let low: UInt32 = 0xffff << 13 // notes 13...28
        if pc == 100 { return (UInt32(truncatingIfNeeded: discrete) & low == low, 0) }
        // In the Electronic and Analog kits 28 is a reverse cymbal.
        let inherited = (pc == 103 || pc == 104) ? low & ~(1 << 28) : low
        return (false, inherited & ~covered)
    }
}
