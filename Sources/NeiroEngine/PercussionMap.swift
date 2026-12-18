// SPDX-License-Identifier: MIT

// A mapping belongs to the selected part, never to the shared SoundFont.
// Only the lookup key changes. MIDI releases, pressure and drum edits still
// address the original key. Rebuild this derived value on snapshot restore.
enum PercussionMap: UInt8 {
    case native, effects1, effects2, liteEffects2

    // MU100 Sound List p. 105, SC-88Pro Owner's Manual p. 175.
    // Unrelated sounds at the same note number must stay silent.
    func key(_ n: Int) -> Int? {
        switch self {
        case .native: return n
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
