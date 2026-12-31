// SPDX-License-Identifier: MIT

// AMEI RP-024 §2.7.2, §2.8.1 and Appendix B. Interpret a standard
// assignment, never a direct SF2 selection, extension or user rule.
// Like the XG routes, this is derived from the MIDI address on restore.
extension PercussionMap {
    // MU100 Sound List, Drum Map. Some banks place XG keys in GM kit
    // slots. Require an identified Standard kit and the full sequence
    // of discrete keys 13…84, with no GM2 tail, in each selected kit.
    // Record a mask at load time so preparation can strip other kits.
    static func gm2XGKits(_ presets: UnsafeBufferPointer<Preset>) -> UInt64 {
        var kits: UInt64 = 0
        for pc in [0, 8, 16, 24, 25, 32, 40, 48] {
            guard let p = Bank.find(128, pc, in: presets)?.pointee else { continue }
            let label = p.normalizedLabel
            let named = switch pc {
            case 0: label == "standardkit1" || label == "standardkit"
            case 8: label == "roomkit"
            case 16: label == "rockkit"
            case 24: label == "electrokit"
            case 25: label == "analogkit"
            case 32: label == "jazzkit"
            case 40: label == "brushkit"
            default: label == "classickit"
            }
            guard named else { continue }
            var mask: UInt128 = 0
            for r in p.regions where r.highVelocity != 0 {
                if r.lowKey != r.highKey { mask = 0; break }
                mask |= 1 << r.lowKey
            }
            if mask == ((UInt128(1) << 85) - (1 << 13)) {
                kits |= 1 << pc
            }
        }
        return kits & 1 == 1 ? kits : 0
    }

    static func gm2(_ pc: Int, substitute: Bool) -> Self {
        switch pc {
        case 0, 8, 16, 24, 25, 32, 40, 48, 56: substitute ? .gm2Substitute : .gm2Kit
        default: .native
        }
    }

    var isGM2: Bool { self == .gm2Kit || self == .gm2Substitute }

    static func gm2Group(_ pc: Int, _ key: Int) -> UInt8 {
        if pc == 56 { return key == 41 || key == 42 ? 7 : 0 }
        switch key {
        case 27, 28: return pc == 48 ? 1 : 0
        case 29: return pc == 48 ? 1 : 7
        case 30: return pc == 48 ? 0 : 7
        case 42, 44, 46: return pc == 48 ? 0 : 1
        case 80, 81: return 2
        case 71, 72: return 3
        case 73, 74: return 4
        case 78, 79: return 5
        case 86, 87: return 6
        default: return 0
        }
    }

    static func gm2Gated(_ pc: Int, _ key: Int) -> Bool {
        (pc == 48 && key == 88) || (pc == 56 && (47...84).contains(key))
    }
}

extension ToneMap {
    func gm2Drum(_ address: borrowing ToneAddress, _ tone: Tone, _ sampleKey: inout Int) -> Tone? {
        let pc = address.request.program, key = sampleKey
        let substitute = address.percussion == .gm2Substitute
        // Preserve any extra keys a real kit provides outside the table.
        if !(27...88).contains(key) { return substitute ? nil : tone }
        let xg = tone.pointee.bank == 128 && bank.layout.gm2XGKits & (1 << tone.pointee.program) != 0
        // Only substitute within a missing kit. An explicit SFX kit keeps
        // the velocity splits, gaps and pitches supplied by the SF2.
        if pc == 56 {
            guard (39...84).contains(key) else { return nil }
            if !substitute { return tone }
            if key < 47 {
                sampleKey = xg ? Self.xgLowKey(key - 12) : key - 12
                return tone
            }
            guard let effect = gm2Effect(key) else { return nil }
            sampleKey = effect.pointee.percussionKey
            return effect
        }
        if pc != 48 && key == 88 { return nil }
        if xg {
            if (27...34).contains(key) && (pc != 48 || key >= 31) {
                sampleKey = Self.xgLowKey(key)
                return tone
            }
            let electronic = tone.pointee.program == 24 || tone.pointee.program == 25
            if key == 85 {
                sampleKey = 30
                return electronic ? bank.find(128, 0) : tone
            }
            if key == 86 || key == 87 {
                sampleKey = key - 73
                return tone
            }
            if electronic && (key == 78 || key == 79) { return bank.find(128, 0) }
            if tone.pointee.program == 40 {
                switch key {
                case 38: sampleKey = 40
                case 39: sampleKey = 38
                case 40: sampleKey = 26
                default: break
                }
            }
        }
        if pc != 48 || (!substitute && !xg) { return tone }
        // A standard kit has its hi-hats elsewhere. Its toms and hats
        // are not chromatic timpani. Use the corresponding GM voice.
        switch key {
        case 27...29: sampleKey = 42 + (key - 27) * 2
        case 30: sampleKey = 51
        case 39: sampleKey = xg ? 30 : 85
        case 41...53: return gm2Capital(47)
        case 88:
            guard let applause = gm2Capital(126) else { return nil }
            sampleKey = applause.pointee.percussionKey
            return applause
        default: break
        }
        return tone
    }

    // GM2 notes 27…34, also used twelve semitones up by its SFX set.
    private static func xgLowKey(_ key: Int) -> Int {
        key == 31 ? 32 : key - 12
    }

    private func gm2Capital(_ program: Int) -> Tone? {
        bank.find(121 << 7, program) ?? bank.find(0, program)
    }

    // Cross-reference the two GM2 sound sets. A failed effect lookup
    // must not fall through to the capital of a different sound family.
    // The two cut directions and the two footsteps share one GM2 voice.
    private func gm2Effect(_ key: Int) -> Tone? {
        let effect: Int
        switch key {
        case 47: return gm2Capital(120)
        case 48, 49: effect = 0
        case 50: effect = 3
        case 51: effect = 16
        case 52...56: effect = key + 44
        case 57: effect = 100
        case 58: return gm2Capital(126)
        case 59...61: effect = key + 6
        case 62: effect = 69
        case 63...69: effect = key + 17
        case 70: return gm2Capital(125)
        case 71: effect = 87
        case 72: return gm2Capital(127)
        case 73...75: effect = key + 39
        case 76...78: effect = key - 28
        case 79...81: effect = key - 47
        case 82: return gm2Capital(122)
        case 83, 84: effect = key - 48
        default: return nil
        }
        if let a = EffectAliases.gsAddress(effect) {
            if let packed = bank.find((121 << 7) | a.bank, a.program) { return packed }
            if let b = bank.layout.gm2Aliases.bank(a.program, a.bank),
               let alias = bank.find(b, a.program) { return alias }
        }
        // Only reuse individual voices accepted by the XG resolver.
        // Do not apply unrelated rules for melodic or XG addresses.
        if let individual = kitEffect(Profile.xg, effect) { return individual }
        return key == 78 ? gm2Capital(123) : nil
    }
}
