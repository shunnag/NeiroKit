// SPDX-License-Identifier: MIT

// GS drum sets assign mutually exclusive notes independently of SF2
// exclusiveClass. Numbers here are MIDI program numbers (zero based).
// SC-55 Owner's Manual pp. 70-71, SC-88Pro pp. 164-175.
enum GSDrumGroups: UInt8 {
    case none, original, map55, standard, electronic
    case orchestra55, orchestra, ethnic, asia, cymbals, effects55, effects, cm

    static func layout(_ map: Int, _ program: Int = 0) -> Self {
        if !Profile.isGS(map) { return .none }
        switch program {
        case 48: return map == Profile.map55 ? .orchestra55 : .orchestra
        case 49: return .ethnic
        case 50, 57, 58: return .none
        case 52: return .asia
        case 53: return .cymbals
        case 56:
            if map == Profile.sc55 { return .none }
            return map == Profile.map55 ? .effects55 : .effects
        case 127: return .cm
        default:
            if map == Profile.sc55 { return .original }
            if map == Profile.map55 { return .map55 }
            if map == Profile.pro {
                switch program {
                case 9...11, 25, 26, 29, 30: return .electronic
                default: break
                }
            }
            return .standard
        }
    }

    func apply(_ keys: UnsafeMutablePointer<DrumKey>) {
        func pair(_ first: Int, _ group: UInt8) {
            keys[first].group = group
            keys[first + 1].group = group
        }
        switch self {
        case .none: break
        case .original, .map55, .standard, .electronic, .orchestra, .orchestra55:
            if self == .orchestra || self == .orchestra55 {
                // 42 / 44 / 46 are timpani in the orchestral set.
                pair(27, 1)
                keys[29].group = 1
            } else {
                keys[42].group = 1
                keys[44].group = 1
                keys[46].group = 1
                if self == .standard || self == .electronic { pair(29, 7) }
            }
            pair(71, 2)
            // The later SC-55 map omits the original guiro group.
            if self != .map55 && self != .orchestra55 { pair(73, 3) }
            pair(78, 4)
            if self != .electronic { pair(80, 5) }
            pair(86, 6)
        case .ethnic:
            pair(51, 1)
            pair(81, 2)
            pair(87, 3)
            pair(89, 4)
            pair(91, 5)
            pair(93, 6)
        case .asia:
            pair(47, 7)
            pair(62, 1)
            pair(64, 2)
            pair(70, 3)
            keys[72].group = 3
            pair(78, 4)
            pair(83, 5)
            pair(85, 6)
        case .cymbals:
            for i in 35...60 { keys[i].group = 1 }
            keys[61].group = 3
            keys[68].group = 3
            keys[62].group = 4
            keys[69].group = 4
        case .effects55, .effects:
            if self == .effects { pair(31, 1) }
            pair(41, 7)
        case .cm:
            keys[42].group = 1
            keys[46].group = 1
        }
    }
}
