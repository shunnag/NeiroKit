// SPDX-License-Identifier: MIT

// SC-88Pro Owner's Manual, drum maps (PDF pp. 166–169 and 173–176).
// High Q and Slap are shared by the usual sets. Orchestra, ethnic
// percussion, effects and custom instruments can use different notes.
struct GSKitHints {
    private(set) var missing: UInt8 = 0
    private(set) var standard = false
    private(set) var gm2Range = false

    // AMEI RP-024, Appendix B. The standard drum kits include
    // the GM2 extension through the surdos, above GM1's last key.
    static var gm2Keys: UInt128 { (UInt128(1) << 88) - (UInt128(1) << 27) }

    init() {}

    init(_ preset: Preset) {
        let label = preset.normalizedLabel
        var used: UInt128 = 0, discrete: UInt128 = 0
        var allSingle = true
        for r in preset.regions where r.highVelocity > 0 {
            used |= (UInt128.max << r.lowKey) & (UInt128.max >> (127 - r.highKey))
            if r.lowKey == r.highKey { discrete |= 1 << r.lowKey } else { allSingle = false }
        }
        // Leave velocity gaps and multi-key layers alone. Require the
        // ordinary GS percussion layout on both sides of a substitution.
        guard used & ((1 << 22) - 1) == 0, discrete >> 29 & 63 == 63,
              [35, 36, 37, 38, 40, 42, 46, 49, 81].allSatisfy({ used & (1 << $0) != 0 }) else {
            return
        }
        let isStandard = ["standard", "standardkit", "standarddrum", "standard01", "standard1"].contains(label)
        if discrete >> 27 & 3 == 3 {
            // These names also occur on native XG layouts. Only accept
            // the complete, discrete 27...87 map, with no extra notes.
            // Do not broaden the source kits for GS Dance or shared keys.
            if allSingle && used == Self.gm2Keys {
                gm2Range = switch preset.program {
                case 16: label == "rockkit"
                case 24: label == "electrokit"
                case 25: label == "analogkit"
                default: false
                }
            }
            standard = isStandard
            return
        }
        let matches = switch preset.program {
        case 0...2: isStandard || ["standard2", "standard3"].contains(label)
        case 8: label == "room" || label == "roomkit"
        case 16: ["power", "powerkit", "rock", "rockkit"].contains(label)
        case 24: ["electronic", "electronickit", "electric"].contains(label)
        case 25: ["tr808", "tr808kit", "analog", "analogkit"].contains(label)
        case 26: label == "dance"
        case 32: label == "jazz" || label == "jazzkit"
        case 40: label == "brush" || label == "brushkit"
        default: false
        }
        if matches { missing = UInt8((~used >> 27) & 3) }
    }

    func needs(_ key: Int) -> Bool {
        (27...28).contains(key) && missing & (1 << (key - 27)) != 0
    }

    // Resolve on the original bank. A prepared subset must never turn
    // two ambiguous alternate kits into one apparently unambiguous hit.
    static func source(_ presets: UnsafeBufferPointer<Preset>) -> Int? {
        var found: Int?
        for p in presets where p.gsKit.standard {
            if p.program == 0 { return 0 }
            if found != nil { return nil }
            found = p.program
        }
        return found
    }
}

extension ToneMap {
    // The SC-88 and SC-88Pro DANCE sets combine electronic drums and
    // drum machines. If the dedicated kit is absent, approximate the
    // electronic kicks, snares and toms with Electronic and use TR-808
    // for the machine hats, cymbals and cowbell when available.
    func danceKit(_ base: Tone, _ note: Int) -> Tone {
        guard let tr808, tr808.pointee.gsDrumKeys & (1 << note) != 0 else { return base }
        switch note {
        case 35, 42, 44, 46, 49, 51, 56: return tr808
        default: return base.pointee.gsDrumKeys & (1 << note) == 0 ? tr808 : base
        }
    }
}
