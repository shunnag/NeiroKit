// SPDX-License-Identifier: MIT

// GM2 Bank Select (AMEI RP-024, §3.3.1 and Appendix A) can describe
// instruments also found in a GS SoundFont, often at a different bank.
// Check both the address and the complete normalized SF2 label at load
// time. Only the results of those checks are read in the render callback.
struct GM2Aliases {
    private var first: UInt128 = 0
    private var second: UInt128 = 0
    private var effects: UInt128 = 0

    init(_ presets: UnsafeBufferPointer<Preset>, gsEffects: UInt128) {
        for pc in 0..<120 {
            guard let tone = Bank.find(8, pc, in: presets) else { continue }
            let label = tone.pointee.normalizedLabel
            if label == Bank.find(0, pc, in: presets)?.pointee.normalizedLabel { continue }
            if Self.firstVariation(pc, label) { first |= 1 << pc }
            if (pc == 38 && label == "synthbass3") || (pc == 80 && label == "sinewave") {
                second |= 1 << pc
            }
        }
        if let tone = Bank.find(16, 25, in: presets),
           tone.pointee.normalizedLabel == "mandolin",
           Bank.find(0, 25, in: presets)?.pointee.normalizedLabel != "mandolin" {
            second |= 1 << 25
        }

        // Only the common effects share a GS variation number. For
        // example, the second scratch and the extra guitar noises are
        // outside the GM2 set. Keep 16 bits per program for PCs 120–127.
        var verified = gsEffects
        while verified != 0 {
            let effect = verified.trailingZeroBitCount
            verified &= verified &- 1
            guard let a = EffectAliases.gsAddress(effect),
                  a.bank <= Self.lastEffect(a.program) else { continue }
            effects |= 1 << Self.index(a.program, a.bank)
        }
    }

    func bank(_ pc: Int, _ variation: Int) -> Int? {
        if pc >= 120 {
            guard variation < 16, effects & (1 << Self.index(pc, variation)) != 0 else { return nil }
            return variation
        }
        if variation == 1, first & (1 << pc) != 0 { return 8 }
        if variation == 2, second & (1 << pc) != 0 { return pc == 25 ? 16 : 8 }
        return nil
    }

    private static func index(_ pc: Int, _ variation: Int) -> Int { (pc - 120) * 16 + variation }

    private static func lastEffect(_ pc: Int) -> Int {
        switch pc {
        case 120: 2
        case 121: 1
        case 123, 127: 3
        case 122, 124, 126: 5
        case 125: 9
        default: 0
        }
    }

    // Descriptive names in GM/GS banks vary. Avoid substring matches:
    // "Bell" alone would also match unrelated percussion.
    private static func firstVariation(_ pc: Int, _ label: String) -> Bool {
        switch pc {
        case 4: label == "detunedep1" || label == "detunedtineep"
        case 5: label == "detunedep2" || label == "detunedfmep"
        case 6: label == "coupledharpsichord"
        case 14: label == "churchbell"
        case 16: label == "detunedorgan1"
        case 17: label == "detunedorgan2"
        case 19: label == "churchorgan2" || label == "churchorg2"
        case 21: label == "italianaccordion" || label == "accordionit"
        case 24: label == "ukulele"
        case 25: label == "12stringguitar" || label == "12strgt"
        case 26: label == "pedalsteel"
        case 28: label == "funkguitar"
        case 30: label == "feedbackguitar" || label == "feedbackgt"
        case 31: label == "guitarfeedback" || label == "gtfeedback"
        case 39: label == "synthbass4"
        case 40: label == "slowviolin"
        case 50: label == "synthstrings3" || label == "synstrings3"
        case 61: label == "brass2"
        case 62: label == "synthbrass3"
        case 63: label == "synthbrass4"
        case 107: label == "taishokoto"
        case 115: label == "castanets"
        case 116: label == "concertbassdrum" || label == "concertbd"
        case 117: label == "melotom2"
        case 118: label == "808tom"
        default: false
        }
    }
}
