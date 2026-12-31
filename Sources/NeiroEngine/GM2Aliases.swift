// SPDX-License-Identifier: MIT

// GM2 Bank Select (AMEI RP-024, §3.3.1 and Appendix A) can describe
// instruments also found in GS or XG banks, often at a different address.
// Check both the address and the complete normalized SF2 label at load
// time. Only the results of those checks are read in the render callback.
struct GM2Aliases {
    private var first: UInt128 = 0
    private var second: UInt128 = 0
    private let effects: UInt128
    private var packed: UInt128 = 0
    private var marked: UInt128 = 0
    private var flat: UInt128 = 0

    init(_ presets: UnsafeBufferPointer<Preset>, gsEffects: UInt128, flatXG: FlatXGEffects) {
        effects = gsEffects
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

        // XG accepts custom names at dedicated SFX addresses. Crossing
        // profiles needs stronger evidence. Require a known effect name
        // as well as the address, including for packed XG banks.
        for p in presets where p.program < 128 && !p.regions.isEmpty {
            let pc = p.program
            let xg: Int
            switch p.bank {
            case 64 << 7: xg = pc
            case 64 where p.label.effect: xg = pc
            case 125:
                // Wind and Stream may be exchanged. That permutation
                // is its own inverse, even in a prepared subset.
                guard let original = flatXG.program(pc) else { continue }
                xg = original
            default: continue
            }
            let original = p.normalizedLabel
            var label = original
            if label.hasPrefix("sfx:") { label.removeFirst(4) }
            else if label.hasPrefix("sfx") { label.removeFirst(3) }
            guard FlatXGEffects.matches(xg, label) else { continue }
            let basic = Bank.find(0, pc, in: presets)?.pointee.normalizedLabel
            if basic == original || basic == label { continue }
            switch p.bank {
            case 125: flat |= 1 << xg
            case 64: marked |= 1 << xg
            default: packed |= 1 << xg
            }
        }
    }

    func bank(_ pc: Int, _ variation: Int) -> Int? {
        if pc >= 120 {
            guard let xg = Self.effect(pc, variation), effects & (1 << xg) != 0 else { return nil }
            return variation
        }
        if variation == 1, first & (1 << pc) != 0 { return 8 }
        if variation == 2, second & (1 << pc) != 0 { return pc == 25 ? 16 : 8 }
        return nil
    }

    func xgPreset(_ pc: Int, _ variation: Int, in bank: borrowing Bank) -> Tone? {
        guard let xg = Self.effect(pc, variation) else { return nil }
        let bit = UInt128(1) << xg
        if packed & bit != 0, let p = bank.find(64 << 7, xg) { return p }
        if marked & bit != 0, let p = bank.find(64, xg) { return p }
        if flat & bit != 0, let target = bank.layout.flatXG.program(xg) { return bank.find(125, target) }
        return nil
    }

    // AMEI RP-024 Appendix A and MU100 Sound List pp. 74, 88.
    // Inverse of EffectAliases.gsAddress only for the 33 shared
    // variations. Scratch Split and the extra guitar noises stay out.
    private static func effect(_ pc: Int, _ variation: Int) -> Int? {
        switch (pc, variation) {
        case (120, 1): 0
        case (120, 2): 3
        case (121, 1): 16
        case (122, 1...5): 31 + variation
        case (123, 1...3): 47 + variation
        case (124, 1): 70
        case (124, 2...4): 63 + variation
        case (124, 5): 69
        case (125, 1...9): 79 + variation
        case (126, 1...5): 95 + variation
        case (127, 1...3): 111 + variation
        default: nil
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
