// SPDX-License-Identifier: MIT

// A mapping belongs to the selected part, never to the shared SoundFont.
// Only the lookup key changes. MIDI releases, pressure and drum edits still
// address the original key. Rebuild this derived value on snapshot restore.
enum PercussionMap: UInt8 {
    case native, effects1, effects2, liteEffects2, drums, xgDrums

    // MU100 Sound List p. 105, SC-88Pro Owner's Manual p. 175.
    // Unrelated sounds at the same note number must stay silent.
    func key(_ n: Int) -> Int? {
        switch self {
        case .native, .drums, .xgDrums: return n
        case .effects1:
            return switch n {
            case 36, 37: n + 12       // guitar cuts
            case 39: 50               // string slap
            case 52: 51               // flute key click
            case 68...70: n + 11      // rain, thunder, wind
            case 71, 72: n + 12       // stream and bubbles
            case 84...86: n - 8       // animals
            default: nil
            }
        case .effects2, .liteEffects2:
            return switch n {
            case 37...39: n + 22      // doors and scratch
            case 41: 62               // chime
            case 52...58: n + 11      // vehicles
            case 59: 71               // starship (skip helicopter)
            case 68...72: n - 16      // voices and footsteps
            case 73: self == .effects2 ? 58 : nil // MU100 applause
            case 84...86: n - 11      // machine gun through explosion
            default: nil
            }
        }
    }

    // The GS SFX slot is also used for custom kits and melodic patches.
    // Require a matching label and discrete percussion zones spanning the
    // expected layout. This runs only while loading the original bank.
    static func hasEffectsKit(_ presets: UnsafeBufferPointer<Preset>) -> Bool {
        guard let tone = Bank.find(128, 56, in: presets) else { return false }
        let p = tone.pointee
        guard ["sfx", "sfxkit", "sfxset", "gssfx", "gssfxkit", "gssfxset"].contains(p.normalizedLabel) else {
            return false
        }
        var keys: UInt128 = 0
        for region in p.regions where region.highVelocity > 0 {
            if region.lowKey == region.highKey { keys |= 1 << region.lowKey }
        }
        return [48, 51, 52, 59, 60, 63, 69, 73, 76, 79, 84].allSatisfy { keys & (1 << $0) != 0 }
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

// MU100 Sound List pp. 101–103, MU80 Sound List p. 38, SC-88Pro
// Owner's Manual pp. 164 and 167. These are musical approximations.
// A hidden kit is used only when present in the current bank. Scanning
// the file records every such destination for independent preparation.
extension ToneMap {
    func xgDrum(_ selected: Tone, _ sampleKey: inout Int) -> Tone? {
        let key = sampleKey, pc = selected.pointee.program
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
            sampleKey = reverseKey
            return reverse
        case 25...28:
            if !brush { kit = brushes }
            sampleKey = key == 25 ? 38 : key == 27 ? 39 : 40
        case 29:
            // Prefer a real roll. For kits without one the voice repeats
            // the selected snare while its MIDI note is held.
            if selected.pointee.gsDrumKeys & (1 << 25) != 0 {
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
        if let kit, kit.pointee.gsDrumKeys & (1 << sampleKey) != 0 { return kit }
        // Some electronic kits leave holes for the common percussion.
        if (35...84).contains(key), let standard, standard.pointee.gsDrumKeys & (1 << key) != 0 {
            sampleKey = key
            return standard
        }
        return nil
    }
}
