// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

enum Profile {
    static let auto = Int(NEIRO_AUTO.rawValue), gm = Int(NEIRO_GM.rawValue)
    static let sc55 = Int(NEIRO_SC55.rawValue), map55 = Int(NEIRO_SC55_MAP.rawValue)
    static let sc88 = Int(NEIRO_SC88.rawValue), pro = Int(NEIRO_SC88_PRO.rawValue)
    static let xg = Int(NEIRO_XG.rawValue), mt32 = Int(NEIRO_MT32.rawValue)
    static let lite = Int(NEIRO_XG_LITE.rawValue), liteExtended = Int(NEIRO_XG_LITE_EXTENDED.rawValue)
    static let gm2 = Int(NEIRO_GM2.rawValue)
    static let last = gm2

    static func isGS(_ p: Int) -> Bool { (sc55...pro).contains(p) }
    static func canUseGSEQ(_ p: Int) -> Bool { p == auto || (map55...pro).contains(p) }
    static func isLite(_ p: Int) -> Bool { p == lite || p == liteExtended }
    static func isXG(_ p: Int) -> Bool { p == xg || isLite(p) }
}

enum Kind {
    static let melodic = Int(NEIRO_MELODIC.rawValue), drum = Int(NEIRO_DRUM.rawValue)
    static let sfx = Int(NEIRO_SFX.rawValue), sfxKit = Int(NEIRO_SFX_KIT.rawValue)
    static let vl = Int(NEIRO_VL.rawValue), sg = Int(NEIRO_SG.rawValue)

    static func sgAddress(_ map: Int, _ msb: Int, _ lsb: Int) -> Bool {
        map == Profile.xg && msb == 82 && lsb == 0
    }

    static func vlAddress(_ msb: Int, _ lsb: Int) -> Bool {
        msb == 33 ? lsb <= 3 : (msb == 81 || msb == 97) && (112...119).contains(lsb)
    }
}

enum Resolution {
    static let exact = UInt8(NEIRO_EXACT.rawValue), rule = UInt8(NEIRO_RULE.rawValue)
    static let alias = UInt8(NEIRO_ALIAS.rawValue), fallback = UInt8(NEIRO_FALLBACK.rawValue)
    static let retained = UInt8(NEIRO_RETAINED.rawValue), silent = UInt8(NEIRO_SILENT.rawValue)
    static let direct = UInt8(NEIRO_DIRECT.rawValue)
}

enum Reason {
    static let program = UInt8(NEIRO_UNKNOWN_PROGRAM.rawValue), bank = UInt8(NEIRO_UNKNOWN_BANK.rawValue)
    static let missing = UInt8(NEIRO_MISSING_PRESET.rawValue), conflict = UInt8(NEIRO_CONFLICTING_PRESET.rawValue)
    static let unused = UInt8(NEIRO_UNUSED_MSB.rawValue), drum = UInt8(NEIRO_DRUM_BANK.rawValue)
}

struct Request {
    var map = 0, kind = 0, msb = 0, lsb = 0, program = 0

    var variation: Int {
        if kind == Kind.drum || kind == Kind.sfxKit || map == Profile.mt32 { return 0 }
        if map == Profile.gm2 { return msb == 121 ? lsb : 0 }
        return Profile.isXG(map) ? lsb : msb
    }
}

struct Choice {
    var preset: Tone?
    let resolution: UInt8
    let variation: Int
    let reason: UInt8
    let percussion: PercussionMap
    var user = GSUserTone()

    init(_ preset: Tone?, _ resolution: UInt8, _ variation: Int = 0, _ reason: UInt8 = 0,
         percussion: PercussionMap = .native) {
        self.percussion = percussion
        self.preset = preset
        self.resolution = resolution
        self.variation = variation
        self.reason = reason
    }

    static func silent(_ reason: UInt8) -> Choice { Choice(nil, Resolution.silent, 0, reason) }
    static func retain(_ reason: UInt8) -> Choice { Choice(nil, Resolution.retained, 0, reason) }
}

// Interpret labels once, off the render thread. Mixed GM, GS and XG banks
// sometimes assign two unrelated sounds to the same numeric variation.
struct LabelHints {
    let effect, xg, numbered, piano1d, piano1v, honky2, upright, honky, jazzBass: Bool

    init(_ name: UnsafePointer<CChar>) {
        func has(_ token: UnsafePointer<CChar>) -> Bool { strstr(name, token) != nil }
        effect = has("Sfx_") || has("SFX") || has("Sfx:")
        xg = has("XG")
        numbered = strlen(name) >= 8 && name[3] == 58 && name[7] == 32 &&
            [0, 1, 2, 4, 5, 6].allSatisfy { (48...57).contains(name[$0]) }
        piano1d = has("Piano 1d")
        piano1v = has("Piano 1v")
        honky2 = has("Honky-tonk 2")
        upright = has("Upright")
        honky = has("Honky")
        jazzBass = has("Jazz Bass")
    }
}

// A prepared subset may not include the patches that identify a bank's
// layout. Keep only the original routing hints, never pointers into the file.
struct ToneLayout {
    let mixed, honky2, effectAtBass: Bool
    let sharedGSKit: Int?
    let hasDanceKit, usesTuningData, gm2DrumsMirrorMelody: Bool
    let melodicBanks, gsEffects, gsKitKeys: UInt128
    let gm2XGKits: UInt64
    let gm2Aliases: GM2Aliases
    let flatXG: FlatXGEffects
    let flatKits: FlatXGKits

    // Some GM compatibility banks alias the entire melodic bank at
    // 120 << 7. Check all 128 labels and sample zones once, before a
    // prepared subset drops the melodic presets needed for comparison.
    private static func mirrorsMelody(_ presets: UnsafeBufferPointer<Preset>) -> Bool {
        for pc in 0..<128 {
            guard let kit = Bank.find(120 << 7, pc, in: presets)?.pointee,
                  let tone = Bank.find(0, pc, in: presets)?.pointee,
                  strcmp(kit.name, tone.name) == 0, kit.regions.count == tone.regions.count else { return false }
            for i in kit.regions.indices {
                let a = kit.regions[i], b = tone.regions[i]
                if a.poolOffset != b.poolOffset || a.length != b.length || a.pcm != b.pcm ||
                    a.lowKey != b.lowKey || a.highKey != b.highKey ||
                    a.lowVelocity != b.lowVelocity || a.highVelocity != b.highVelocity ||
                    a.sampleRate != b.sampleRate || a.correction != b.correction ||
                    a.loopBegin != b.loopBegin || a.loopEnd != b.loopEnd ||
                    a.defaultMask != b.defaultMask || a.gen.values != b.gen.values ||
                    a.modulators.count != b.modulators.count { return false }
                for j in a.modulators.indices {
                    let x = a.modulators[j], y = b.modulators[j]
                    if x.amount != y.amount || !x.matches(y) { return false }
                }
            }
        }
        return true
    }

    init(_ presets: UnsafeBufferPointer<Preset>) {
        func label(_ bank: Int, _ pc: Int) -> LabelHints? {
            Bank.find(bank, pc, in: presets)?.pointee.label
        }
        let kit = label(126, 0)
        mixed = kit?.xg == true && kit?.effect == true &&
            (label(64, 0)?.effect == true || label(128, 100)?.xg == true)
        honky2 = label(8, 3)?.honky2 == true
        effectAtBass = label(64, 33)?.effect == true
        flatXG = FlatXGEffects(presets)
        flatKits = FlatXGKits(presets)
        var mask: UInt128 = 0
        for p in presets where p.bank < 128 && (p.bank == 0 || !flatXG.isEffect(p)) {
            mask |= 1 << p.bank
        }
        melodicBanks = mask
        gm2DrumsMirrorMelody = Self.mirrorsMelody(presets)
        gm2XGKits = PercussionMap.gm2XGKits(presets)
        gsEffects = EffectAliases.matches(presets)
        gm2Aliases = GM2Aliases(presets, gsEffects: gsEffects, flatXG: flatXG)
        gsKitKeys = PercussionMap.effectsKeys(presets)
        sharedGSKit = GSKitHints.source(presets)
        hasDanceKit = Bank.find(128, 26, in: presets) != nil
        usesTuningData = presets.contains { p in
            p.regions.contains { $0.modulators.contains(where: \.usesTuningData) }
        }
    }
}

private struct Rule {
    let key, index: Int
    let preset: Tone?

    static func key(_ map: Int, _ kind: Int, _ variation: Int, _ pc: Int) -> Int {
        (map << 17) | (kind << 14) | (variation << 7) | pc
    }
}

struct ToneMap {
    let bank: Bank
    private var rules = UnsafeBufferPointer<Rule>(start: nil, count: 0)
    private var firstMelodic: Tone?
    var useGMForMissingVL = false
    var extendMelodicRange = false
    var useBreathForVLPressure = false
    var vlSlots = VLSlots()
    var users: GSUserTones
    var userKits: GSUserKits
    let standard, jazz, brushes, reverse, fingerSnap, beep, ethnicSnap, standardXG, flatStandard: Tone?
    let sharedGS, electronic, tr808, asia, taiko: Tone?
    private var mixed: Bool { bank.layout.mixed }

    init(_ bank: Bank, _ storage: Storage) throws {
        self.bank = bank
        users = try GSUserTones(storage)
        userKits = try GSUserKits(storage)
        func drum(_ program: Int) -> Tone? {
            guard let kit = bank.find(128, program), kit.pointee.gsDrumKeys != 0 else { return nil }
            return kit
        }
        standard = drum(0)
        sharedGS = bank.layout.sharedGSKit.flatMap { bank.find(128, $0) }
        electronic = drum(24)
        tr808 = drum(25)
        let xg = bank.find(128, 100)
        standardXG = xg?.pointee.standardXG == true ? xg : nil
        let primary = bank.layout.gm2XGKits & 1 != 0 ? bank.find(128, 0) : nil
        flatStandard = primary ?? (bank.layout.flatKits.standard2 ? bank.find(128, 1) : nil)
        jazz = drum(32)
        brushes = drum(40)
        func individual(_ b: Int, _ p: Int, _ label: String) -> Tone? {
            guard let tone = bank.find(b, p), tone.pointee.normalizedLabel == label,
                  !tone.pointee.regions.isEmpty else { return nil }
            return tone
        }
        asia = Self.asiaKit(bank)
        taiko = individual(0, 116, "taikodrum") ?? individual(0, 116, "taiko")
        reverse = individual(0, 119, "reversecymbal")
        fingerSnap = individual(24, 115, "fingersnaps")
        beep = individual(11, 124, "mc500beep")
        ethnicSnap = Self.ethnicSnap(bank)
        for i in bank.presets.indices {
            let preset = bank.presets[i]
            if preset.bank >= 128 || (preset.bank != 0 && bank.layout.flatXG.isEffect(preset)) { continue }
            firstMelodic = bank.presets.baseAddress! + i
            break
        }
    }

    // Build and validate the replacement before publishing any of it.
    mutating func configure(_ source: UnsafePointer<NeiroMappingRule>?, _ count: Int,
                            storage: Storage) throws {
        guard (0...65_536).contains(count), source != nil || count == 0 else {
            throw Failure(NEIRO_ERROR_RULE, "Invalid mapping array or count")
        }
        var next: [Rule] = []
        next.reserveCapacity(count)
        for i in 0..<count {
            let r = source![i]
            let map = Int(r.map), kind = Int(r.kind), variation = Int(r.variation), pc = Int(r.program)
            guard map <= Profile.last, kind <= Kind.sg, variation <= 127, pc <= 127, r.silent <= 1,
                  kind < Kind.sfx || Profile.isXG(map),
                  kind != Kind.sg || (map == Profile.xg && variation == 0),
                  kind != Kind.vl || variation <= 3 || (112...119).contains(variation),
                  map != Profile.mt32 || (variation == 0 && (kind != Kind.drum || pc == 0)),
                  variation == 0 || (kind != Kind.drum && kind != Kind.sfxKit && map != Profile.gm) else {
                throw Failure(NEIRO_ERROR_RULE, "Invalid MIDI mapping address", rule: i)
            }
            let p = r.silent != 0 ? nil : bank.find(Int(r.bank), Int(r.preset))
            if p == nil && r.silent == 0 {
                throw Failure(NEIRO_ERROR_MISSING_PRESET, "Mapping target not found", rule: i)
            }
            next.append(Rule(key: Rule.key(map, kind, variation, pc), index: i, preset: p))
        }
        next.sort { $0.key < $1.key }
        for i in next.indices.dropFirst() where next[i - 1].key == next[i].key {
            throw Failure(NEIRO_ERROR_DUPLICATE_RULE, "Duplicate MIDI mapping address", rule: next[i].index)
        }
        rules = try storage.copy(next)
    }

    func markRuleTargets(_ marks: PresetMarks) {
        for rule in rules { marks.include(rule.preset) }
    }

    private func lookup(_ request: Request, _ variation: Int) -> Rule? {
        let key = Rule.key(request.map, request.kind, variation, request.program)
        var low = 0, high = rules.count
        while low < high {
            let mid = (low + high) / 2
            if rules[mid].key < key { low = mid + 1 } else { high = mid }
        }
        return low < rules.count && rules[low].key == key ? rules[low] : nil
    }

    private func basic(_ pc: Int, _ reason: UInt8 = Reason.missing) -> Choice {
        guard let p = bank.find(0, pc) ?? bank.find(0, 0) ?? firstMelodic else { return .silent(reason) }
        return Choice(p, Resolution.fallback, 0, reason)
    }

    // A flat bank 1 may be a GS or XG variation of a different instrument.
    // After explicit rules and packed banks, only use flat variations
    // that were recognized by name and address when the bank loaded.
    private func gm2(_ r: Request) -> Choice {
        let drum = r.kind == Kind.drum
        let msb = drum ? 120 : 121
        let pc = r.program
        let recognized = r.msb == msb
        let mirror = drum && bank.layout.gm2DrumsMirrorMelody
        let reason = recognized ? Reason.missing : Reason.unused
        if recognized && r.lsb != 0, let p = bank.find((msb << 7) | r.lsb, pc) {
            return Choice(p, Resolution.exact, r.lsb)
        }
        if !drum && recognized && r.lsb != 0 {
            if let b = bank.layout.gm2Aliases.bank(pc, r.lsb), let p = bank.find(b, pc) {
                return Choice(p, Resolution.alias, r.lsb)
            }
            if pc >= 120, let p = bank.layout.gm2Aliases.xgPreset(pc, r.lsb, in: bank) {
                return Choice(p, Resolution.alias, r.lsb)
            }
            if let rule = lookup(r, 0) { return Choice(rule.preset, Resolution.rule, 0, reason) }
        }
        let capital = mirror ? nil : bank.find(msb << 7, pc)
        if let p = capital ?? bank.find(drum ? 128 : 0, pc) {
            if recognized && r.lsb == 0 {
                let layout: PercussionMap = drum ? .gm2(pc, substitute: false) : .native
                return Choice(p, Resolution.exact, percussion: layout)
            }
            return Choice(p, Resolution.fallback, 0, reason)
        }
        // With a partial GM bank, a different program (often piano) would
        // mask the absence of the requested capital tone.
        if !drum { return .silent(reason) }
        if pc != 0, let kit = lookup(Request(map: Profile.gm2, kind: Kind.drum), 0) {
            return Choice(kit.preset, Resolution.rule, 0, reason)
        }
        if let p = (mirror ? nil : bank.find(120 << 7, 0)) ?? bank.find(128, 0) {
            let layout: PercussionMap = recognized && r.lsb == 0 ? .gm2(pc, substitute: true) : .native
            return Choice(p, Resolution.fallback, 0, reason, percussion: layout)
        }
        return .silent(reason)
    }

    private func gsTone(_ map: Int, _ variation: Int, _ pc: Int) -> Bool {
        let mask = switch map {
        case Profile.sc55: Programs.original55(variation)
        case Profile.map55: Programs.map55(variation)
        case Profile.sc88: Programs.map88(variation)
        default: Programs.mapPro(variation)
        }
        return mask & (1 << pc) != 0
    }

    private func gsKit(_ map: Int, _ pc: Int) -> Bool {
        switch pc {
        case 0, 8, 16, 24, 25, 32, 40, 48, 56: true
        case 127: map == Profile.sc55 || map == Profile.map55
        case 1, 26, 49, 50, 57: map == Profile.sc88 || map == Profile.pro
        case 2, 9, 10, 11, 27, 28, 29, 30, 52, 53, 58: map == Profile.pro
        default: false
        }
    }

    private func gs(_ r: Request) -> Choice {
        let pc = r.program
        var b = r.msb
        if r.kind == Kind.drum {
            guard gsKit(r.map, pc) else { return .retain(Reason.program) }
            if pc == 26 && !bank.layout.hasDanceKit, let electronic {
                return Choice(electronic, Resolution.fallback, 0, Reason.missing, percussion: .gsDance)
            }
            guard let p = bank.find(128, pc) else { return .retain(Reason.missing) }
            let share = p.pointee.gsKit.missing != 0 && sharedGS != nil
            return Choice(p, Resolution.exact, percussion: share ? .gsShared : .native)
        }
        var reason: UInt8 = 0
        if !gsTone(r.map, b, pc) {
            // The SC-55 groups sub-capitals in eights. Later models keep
            // the current sound when receiving an undefined program.
            if r.map != Profile.sc55 { return .retain(Reason.program) }
            if pc >= 120 || b >= 64 { return .silent(Reason.program) }
            b &= 0x78
            if !gsTone(r.map, b, pc) { b = 0 }
            reason = Reason.program
            if let rule = lookup(r, b) { return Choice(rule.preset, Resolution.rule, b, reason) }
        }
        var p = bank.find(b, pc)
        if (b == 126 || b == 64 || b == 125), let candidate = p,
           bank.layout.flatXG.isEffect(candidate.pointee) {
            p = nil
            reason = Reason.conflict
        }
        if mixed && r.map != Profile.pro {
            if b == 16 && pc == 0, let q = bank.find(2, 0), q.pointee.label.piano1d {
                return Choice(q, Resolution.alias, b)
            }
            if b == 16 && pc == 4 && r.map == Profile.map55, let q = bank.find(2, 4), q.pointee.label.piano1v {
                return Choice(q, Resolution.alias, b)
            }
            if b == 8 && pc == 3 && bank.layout.honky2 {
                if r.map == Profile.sc88, let q = bank.find(8, 0), q.pointee.label.upright {
                    return Choice(q, Resolution.alias, b)
                }
                if r.map == Profile.map55, let q = bank.find(0, 3), q.pointee.label.honky {
                    return Choice(q, Resolution.alias, b)
                }
            }
        }
        if let p { return Choice(p, reason == 0 ? Resolution.exact : Resolution.fallback, b, reason) }
        if reason == 0 { reason = Reason.missing }
        if pc >= 120 && b != 0 { return .silent(reason) }
        if b != 0, let rule = lookup(r, 0) { return Choice(rule.preset, Resolution.rule, 0, reason) }
        return basic(pc, reason)
    }

    private func xgKit(_ pc: Int, _ lite: Bool) -> Choice {
        if let kit = bank.find(127 << 7, pc) {
            return Choice(kit, Resolution.exact, percussion: .xgDrums)
        }
        // Some combined banks place eight XG kits after their GS kits.
        let alias = switch pc {
        case 0: 100
        case 8: 101
        case 16: 102
        case 24: 103
        case 25: 104
        case 32: 105
        case 40: 106
        case 48: 107
        default: -1
        }
        if alias >= 0, let kit = bank.find(128, alias), kit.pointee.label.xg {
            return Choice(kit, Resolution.alias, percussion: .xgDrums)
        }
        if mixed && !lite && pc != 1 && alias < 0 { return .retain(Reason.program) }
        guard let kit = bank.find(128, pc) else { return .retain(Reason.missing) }
        if kit.pointee.xgDrumSourceKeys != 0 {
            return Choice(kit, Resolution.fallback, 0, Reason.missing, percussion: .drums)
        }
        if pc == 1 && mixed && standardXG != nil && kit.pointee.sharedXGKeys != 0 {
            return Choice(kit, Resolution.exact, percussion: .partialStandard)
        }
        return Choice(kit, Resolution.exact)
    }

    // A missing SFX kit key can have an individual XG or GS voice.
    // Reuse the same bank and label checks as MSB 64. Rules for an
    // unrelated, melodic SFX selection must not remap the kit.
    func kitEffect(_ map: Int, _ pc: Int) -> Tone? {
        xg(Request(map: map, kind: Kind.sfx, msb: 64, program: pc), 0).preset
    }

    // Direct MIDI rules have already won in resolve. Check for a packed
    // SF2 preset before applying any substitutions, even in table holes.
    private func vlTone(_ r: Request) -> Choice {
        let pc = r.program
        if let p = bank.find((r.msb << 7) | r.lsb, pc) {
            return Choice(p, Resolution.exact, r.lsb)
        }
        if r.msb == 81 && r.lsb != 112 && !VLPrograms.present(r.lsb, pc) && VLPrograms.present(112, pc) {
            if let rule = lookup(r, 112) { return Choice(rule.preset, Resolution.rule, 112, Reason.program) }
            if let p = bank.find((81 << 7) | 112, pc) {
                return Choice(p, Resolution.fallback, 112, Reason.program)
            }
        }
        var source = r
        if r.msb == 33 && r.lsb == 3, let pointer = vlSlots.source(pc) {
            source.lsb = pointer.bank
            source.program = pointer.program
            if let rule = lookup(source, pointer.bank) {
                return Choice(rule.preset, Resolution.rule, pointer.bank, Reason.missing)
            }
            if let p = bank.find((33 << 7) | pointer.bank, pointer.program) {
                return Choice(p, Resolution.fallback, pointer.bank, Reason.missing)
            }
        }
        // MSB 97 explicitly permits the same basic program. Do not
        // turn unknown slots into a piano or affect melodic bank history.
        guard let substitute = r.msb == 97 ? pc : (useGMForMissingVL ? VLPrograms.substitute(source) : nil) else {
            return .silent(Reason.missing)
        }
        let base = Request(map: r.map, kind: Kind.melodic, program: substitute)
        if let rule = lookup(base, 0) { return Choice(rule.preset, Resolution.rule, 0, Reason.missing) }
        guard let p = bank.find(0, substitute) else { return .silent(Reason.missing) }
        return Choice(p, Resolution.fallback, 0, Reason.missing)
    }

    private func xg(_ r: Request, _ previousLSB: Int) -> Choice {
        let pc = r.program
        var b = r.lsb
        if r.kind == Kind.vl { return vlTone(r) }
        // Yamaha PLG100-SG tutorial, p. 17. Without an SG bank or an
        // explicit rule, leave this part silent. Never borrow a GM voice.
        if r.kind == Kind.sg {
            guard let p = bank.find(82 << 7, pc) else { return .silent(Reason.missing) }
            return Choice(p, Resolution.exact)
        }
        let lite = Profile.isLite(r.map)
        if lite && r.kind != Kind.melodic {
            if r.kind == Kind.sfx && b != 0 { return .silent(Reason.bank) }
            if !XGLite.accepts(r.map, r.kind, pc) {
                return r.kind == Kind.drum ? .retain(Reason.program) : .silent(Reason.program)
            }
        }
        if r.kind == Kind.drum { return xgKit(pc, lite) }
        if r.kind == Kind.sfxKit {
            if let kit = bank.find(126 << 7, pc) { return Choice(kit, Resolution.exact) }
            if let p = bank.find(126, pc) {
                if p.pointee.label.effect || p.pointee.label.xg { return Choice(p, Resolution.alias) }
                return .silent(Reason.conflict)
            }
            if !lite && pc == 32, let kit = asia ?? sakuraStandard {
                return Choice(kit, Resolution.fallback, 0, Reason.missing, percussion: .sakura)
            }
            guard pc < 2 else { return .silent(Reason.missing) }
            let route: PercussionMap = pc == 0
                ? (lite ? .liteEffects1 : .effects1)
                : (lite ? .liteEffects2 : .effects2)
            let keys = pc == 0 ? bank.layout.flatKits.first : bank.layout.flatKits.second
            if keys != 0, let kit = bank.find(128, 98 + pc) {
                return Choice(kit, Resolution.alias, percussion: route)
            }
            guard bank.layout.gsKitKeys != 0, let kit = bank.find(128, 56) else { return .silent(Reason.missing) }
            return Choice(kit, Resolution.fallback, 0, Reason.missing, percussion: route)
        }
        if r.kind == Kind.sfx {
            if let p = bank.find((64 << 7) | b, pc) { return Choice(p, Resolution.exact, b) }
            if b != 0 { return .silent(Reason.bank) }
            if mixed && !lite && !Programs.effect(pc) { return .silent(Reason.program) }
            if let p = bank.find(64, pc), p.pointee.label.effect { return Choice(p, Resolution.alias) }
            if let target = bank.layout.flatXG.program(pc), let p = bank.find(125, target) {
                return Choice(p, Resolution.alias)
            }
            // SC-55 sets have only one scratch. Use the same variant for
            // Scratch Split only if the original bank lacked Scratch 2.
            let mask = bank.layout.gsEffects
            let effect = pc == 68 && mask & (1 << 68) == 0 ? 67 : pc
            if mask & (1 << effect) != 0, let address = EffectAliases.gsAddress(effect),
               let p = bank.find(address.bank, address.program) {
                return Choice(p, Resolution.fallback, 0, Reason.missing)
            }
            return .silent(Reason.missing)
        }
        let listed = mixed || lite
        var variations = lite ? XGLite.programs(r.map, b) : Programs.mu80(b)
        var reason: UInt8 = 0
        if b != 0 && (listed ? variations == 0 : bank.layout.melodicBanks & (1 << b) == 0) {
            b = previousLSB
            variations = lite ? XGLite.programs(r.map, b) : Programs.mu80(b)
            reason = Reason.bank
            if let rule = lookup(r, b) { return Choice(rule.preset, Resolution.rule, b, reason) }
        }
        let p = bank.find(b, pc)
        if b == 64 && pc == 33 && (!lite || variations & (1 << pc) != 0) && bank.layout.effectAtBass,
           let bass = bank.find(2, pc), bass.pointee.label.jazzBass {
            return Choice(bass, Resolution.alias, b, reason)
        }
        if listed && variations & (1 << pc) == 0 {
            if reason == 0 { reason = Reason.program }
        } else if b != 0, let p, bank.layout.flatXG.isEffect(p.pointee) ||
                    (mixed && p.pointee.label.numbered && gsTone(Profile.pro, b, pc)) {
            if reason == 0 { reason = Reason.conflict }
        } else if let p {
            return Choice(p, reason == 0 ? Resolution.exact : Resolution.fallback, b, reason)
        }
        if reason == 0 { reason = Reason.missing }
        if b != 0, let rule = lookup(r, 0) { return Choice(rule.preset, Resolution.rule, 0, reason) }
        return basic(pc, reason)
    }

    // Look up a base GS object without following user pointers again.
    func gsSource(_ source: Request) -> Choice {
        if let rule = lookup(source, source.variation) {
            return Choice(rule.preset, Resolution.rule, source.variation)
        }
        return gs(source)
    }

    func resolve(_ r: Request, _ previousLSB: Int, _ voiceMap: MUSettings.VoiceMap) -> Choice {
        // Unused XG MSBs must not inherit a rule for MSB 64. A pending
        // nonzero GS variation suppresses percussion program changes.
        if r.kind == Kind.sfx && r.msb != 64 { return .silent(Reason.unused) }
        let gsMap = (Profile.sc55...Profile.pro).contains(r.map)
        if gsMap && r.kind == Kind.drum && r.msb != 0 { return .retain(Reason.drum) }
        if let rule = lookup(r, r.variation) { return Choice(rule.preset, Resolution.rule, r.variation) }
        // An explicit rule at 0/0 wins. An MU variant still represents
        // variation zero for subsequent unknown-bank fallback.
        if voiceMap != .unspecified && r.capital, let rule = lookup(r, voiceMap.variation) {
            return Choice(rule.preset, Resolution.rule)
        }
        if Profile.isXG(r.map) { return xg(r, previousLSB) }
        if r.map == Profile.gm2 { return gm2(r) }
        if gsMap {
            if let set = r.userDrumSet, userKits.mask(set) != 0 { return userKit(set, r.map) }
            if users.edited, let i = r.userInstrument, let source = users[i].source {
                let choice = gsSource(source)
                var result = Choice(choice.preset,
                                    choice.resolution == Resolution.exact ? Resolution.alias :
                                      choice.resolution == Resolution.retained ? Resolution.silent : choice.resolution,
                                    r.msb, choice.reason)
                result.user = users[i]
                return result
            }
            return gs(r)
        }
        if r.kind == Kind.drum {
            let kit = r.map == Profile.mt32 ? 127 : r.program
            if let p = bank.find(128, kit) { return Choice(p, Resolution.exact) }
            if let p = bank.find(128, 0) { return Choice(p, Resolution.fallback, 0, Reason.missing) }
            return .silent(Reason.missing)
        }
        if r.map == Profile.mt32 {
            if let p = bank.find(127, r.program) { return Choice(p, Resolution.exact) }
            return basic(Programs.mt32(r.program))
        }
        var p = bank.find(r.msb, r.program)
        if p == nil && r.msb == 0 && r.lsb != 0 { p = bank.find(r.lsb, r.program) }
        if let p { return Choice(p, Resolution.exact, r.msb) }
        return basic(r.program)
    }
}
