// SPDX-License-Identifier: MIT

extension Preset {
    // Called at load time, before the first Program Change.
    var normalizedLabel: String {
        String(cString: name + (label.numbered ? 8 : 0)).lowercased().filter { !" .-_/".contains($0) }
    }
}

// MU100 Sound List pp. 74 and 88, PSR-E473 Data List pp. 10–11,
// SC-88Pro Owner's Manual instrument list (PDF pp. 162–163).
// Program numbers in this file are zero based. Some GM/GS banks provide
// the matching individual effects without an XG MSB 64 bank.
enum EffectAliases {
    static func gsAddress(_ xg: Int) -> (bank: Int, program: Int)? {
        switch xg {
        case 0: (1, 120)
        case 1, 2: (xg + 2, 120)
        case 3: (2, 120)
        case 4, 5: (xg + 1, 120)
        case 16: (1, 121)
        case 32...36: (xg - 31, 122)
        case 48...52: (xg - 47, 123)
        case 65...67: (xg - 63, 124)
        case 68: (7, 124)
        case 69: (5, 124)
        case 70: (1, 124)
        case 80...88: (xg - 79, 125)
        case 96...101: (xg - 95, 126)
        case 112...114: (xg - 111, 127)
        default: nil
        }
    }

    // Check complete labels as well as addresses. Bare program numbers
    // overlap with unrelated user patches. Do this only when loading the
    // bank so live Program Change needs a bit test and a preset lookup.
    static func matches(_ presets: UnsafeBufferPointer<Preset>) -> UInt128 {
        var accepted: UInt128 = 0
        for xg in 0..<128 {
            guard let target = gsAddress(xg),
                  let preset = Bank.find(target.bank, target.program, in: presets) else { continue }
            if matches(xg, preset.pointee.normalizedLabel) { accepted |= 1 << xg }
        }
        return accepted
    }

    fileprivate static func matches(_ xg: Int, _ key: String) -> Bool {
        switch xg {
        case 0: ["gtcutnoise", "gtrcutnoise", "guitarcutnoise", "cuttingnoise1"].contains(key)
        case 1: ["gtcutnz2", "gtcutnoise2", "cuttingnoise2"].contains(key)
        case 2: ["distcutnoiz", "distcutnz", "distcutnoise"].contains(key)
        case 3: key == "stringslap"
        case 4: key == "bassslide"
        case 5: key == "pickscrape"
        case 16: key == "flkeyclick" || key == "flutekeyclick"
        case 32: key == "rain" || key == "shower"
        case 33: key == "thunder"
        case 34: key == "wind"
        case 35: key == "stream" || key == "streamriver"
        case 36: key == "bubble" || key == "bubbles"
        case 48: key == "dog"
        case 49: key == "horsegallop" || key == "horse"
        case 50: key == "bird2" || key == "birdtweet2"
        case 51: key == "kitty"
        case 52: key == "growl"
        case 65: ["doorcreaking", "creaking", "doorsqueak"].contains(key)
        case 66: key == "door" || key == "doorslam"
        case 67: key == "scratch" || key == "scratchcut"
        case 68: key == "scratch2" || key == "scratchsplit"
        case 69: key == "windchimes" || key == "windchime"
        case 70: key == "telephone2" || key == "telephonering2"
        case 80: key == "carengine" || key == "carengineignition"
        case 81: key == "carstop" || key == "cartiressqueal"
        case 82: key == "carpass" || key == "carpassing"
        case 83: key == "carcrash"
        case 84: key == "siren"
        case 85: key == "train"
        case 86: key == "jetplane"
        case 87: key == "starship"
        case 88: key == "burstnoise" || key == "burst"
        case 96: ["laugh", "laughing", "laughs"].contains(key)
        case 97: key == "scream" || key == "screaming"
        case 98: key == "punch"
        case 99: key == "heartbeat"
        case 100: key == "footsteps" || key == "footstep"
        case 101: key == "applause2"
        case 112: key == "machinegun"
        case 113: key == "lasergun" || key == "lazergun"
        case 114: key == "explosion"
        default: false
        }
    }
}

// Some SF2 files put XG effects in flat bank 125 without marking the
// labels as SFX. Keep the classification from the complete bank when
// preparing a subset, even if the second half of a pair is absent.
struct FlatXGEffects {
    private let programs: UInt128
    private let swappedWindAndStream: Bool

    init(_ presets: UnsafeBufferPointer<Preset>) {
        var bits: UInt128 = 0
        var stream = false, wind = false
        for p in presets where p.bank == 125 && p.program < 128 {
            let pc = p.program
            if p.label.effect {
                bits |= 1 << pc
                continue
            }
            guard Programs.effect(pc), !p.regions.isEmpty else { continue }
            let name = p.normalizedLabel
            if name == Bank.find(0, pc, in: presets)?.pointee.normalizedLabel { continue }
            if Self.matches(pc, name) { bits |= 1 << pc }
            // MU100 Sound List p. 74, programs 35 and 36 (one based).
            // Accept reversed addresses only with both labels present.
            if pc == 34 { stream = Self.matches(35, name) }
            if pc == 35 { wind = Self.matches(34, name) }
        }
        swappedWindAndStream = stream && wind
        if swappedWindAndStream { bits |= 3 << 34 }
        programs = bits
    }

    func isEffect(_ p: Preset) -> Bool { p.label.effect || (p.bank == 125 && contains(p.program)) }

    private func contains(_ pc: Int) -> Bool { programs & (1 << pc) != 0 }

    func program(_ pc: Int) -> Int? {
        guard contains(pc) else { return nil }
        return swappedWindAndStream && (pc == 34 || pc == 35) ? pc ^ 1 : pc
    }

    // The same effect can have a longer name than the display on a
    // hardware module. Match the whole normalized label at its address.
    private static func matches(_ pc: Int, _ name: String) -> Bool {
        if EffectAliases.matches(pc, name) { return true }
        switch pc {
        case 0: return name == "guitarcut1"
        case 1: return name == "guitarcut2"
        case 16: return name == "keyclick"
        case 32: return name == "rainambience"
        case 34: return name == "windgust"
        case 37: return name == "feed"
        case 54: return name == "ghost"
        case 55: return name == "maou"
        case 64: return name == "telephonecall" || name == "phonecall" || name == "phoncall"
        case 65: return name == "dooropen" || name == "doorsqek"
        case 66: return name == "doorclose"
        case 80: return name == "carstart"
        case 81: return name == "carbrake"
        case 89: return name == "rollercoaster"
        case 90: return name == "submarin" || name == "submarine" || name == "underwater"
        case 115: return name == "firework" || name == "fireworks"
        default: return false
        }
    }
}
