// SPDX-License-Identifier: MIT

// MU100 Sound List p. 105, SC-88Pro instrument list (PDF p. 170).
// Use the nearest percussion families in this SF2. An explicit kit,
// including a user rule, always retains its original keyboard layout.
extension ToneMap {
    static func asiaKit(_ bank: Bank) -> Tone? {
        guard let p = bank.find(128, 52) else { return nil }
        let label = p.pointee.normalizedLabel
        guard label == "asia" || label == "asiakit" || label == "asiaset" else { return nil }
        var keys: UInt128 = 0
        for r in p.pointee.regions where r.lowKey == r.highKey && r.highVelocity > 0 {
            keys |= 1 << r.lowKey
        }
        guard keys >> 50 & 0x1ff == 0x1ff,
              [60, 61, 67, 68, 69, 73].allSatisfy({ keys & (1 << $0) != 0 }) else { return nil }
        return p
    }

    var sakuraStandard: Tone? { standard ?? standardXG ?? sharedGS ?? flatStandard }

    func sakura(_ sampleKey: inout Int) -> Tone? {
        let key = sampleKey
        if let asia, key != 46 {
            switch key {
            case 36: sampleKey = 73               // gong
            case 37: sampleKey = 58               // low kotsuzumi
            case 38, 41: sampleKey = 57           // high kotsuzumi
            case 39, 40: sampleKey = 56           // ohkawa
            case 42, 43: sampleKey = 53           // shimedaiko
            case 44: sampleKey = 50               // wadaiko
            case 45: sampleKey = 51               // wadaiko rim
            case 47: sampleKey = 60               // buk
            case 48: sampleKey = 68               // jang-gu
            case 49: sampleKey = 67
            case 50, 52: sampleKey = 61           // drum rims
            case 51, 53: sampleKey = 69
            case 54...58: sampleKey = 54          // atarigane
            default: return nil
            }
            return asia
        }
        // Ordinary drum keys have the same meaning in the GS and XG
        // standard kits here. Leave the gaps above and below intact.
        switch key {
        case 36: sampleKey = 52
        case 37: sampleKey = 64
        case 38, 41: sampleKey = 63
        case 39, 40: sampleKey = 62
        case 42: sampleKey = 50
        case 43: sampleKey = 48
        case 44:
            if let taiko {
                sampleKey = taiko.pointee.percussionKey
                return taiko
            }
            sampleKey = 41
        case 45, 50...53: sampleKey = 37
        case 46: sampleKey = 54
        case 47: sampleKey = 43
        case 48: sampleKey = 45
        case 49: sampleKey = 47
        case 54...58: sampleKey = 56
        default: return nil
        }
        return sakuraStandard
    }
}
