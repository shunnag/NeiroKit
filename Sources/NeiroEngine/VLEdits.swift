// SPDX-License-Identifier: MIT

// PLG100-VL MIDI Data Format, Multi Part 08 0p 70 and 71. Store these
// edits before a VL program change but apply them to VL voices only.
// The lower limit is independent of the upper wheel range. Setting
// the latter also selects the opposite polarity for the low limit.
struct VLEdits: Equatable {
    // Zero is outside the wire range. Until 08 nn 70 is received,
    // a normal RPN 0 bend range governs both directions, including
    // the fractional semitones of a host's existing pitch setup.
    var lower: UInt8 = 0, depth: UInt8 = 64

    mutating func setUpper(_ high: Int) {
        if lower == 0 { return }
        if (high > 0 && lower > 64) || (high < 0 && lower < 64) {
            lower = 128 - lower
        }
    }

    var filterCents: Float { Float(Int(depth) - 64) * 100 }
}
