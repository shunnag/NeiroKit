// SPDX-License-Identifier: MIT
#include "ToneMap.hpp"
#include "Diagnostic.hpp"
#include "Programs.hpp"
#include <algorithm>
#include <string_view>

namespace neiro {
namespace {
using namespace programs;

unsigned indexFor(unsigned map, unsigned kind, unsigned bank, unsigned pc) {
    return (map << 16) | (kind << 14) | (bank << 7) | pc;
}

bool named(const Preset *p, std::string_view token) {
    return p && p->name.find(token) != std::string::npos;
}

bool effectLabel(const Preset *p) {
    return named(p, "Sfx_") || named(p, "SFX") || named(p, "Sfx:");
}

bool numbered(const Preset *p) {
    // Some combined banks prefix GS tones with a numeric address.
    if (!p || p->name.size() < 8 || p->name[3] != ':' || p->name[7] != ' ') return false;
    for (int i : {0, 1, 2, 4, 5, 6}) if (p->name[i] < '0' || p->name[i] > '9') return false;
    return true;
}

bool gsTone(unsigned map, unsigned bank, unsigned pc) {
    const auto *r = map == NEIRO_SC55 ? row(original55, bank) :
                    map == NEIRO_SC55_MAP ? row(map55, bank) :
                    map == NEIRO_SC88 ? row(map88, bank) : row(mapPro, bank);
    return r && r->contains(pc);
}

bool gsKit(unsigned map, unsigned pc) {
    switch (pc) {
        case 0: case 8: case 16: case 24: case 25: case 32: case 40: case 48: case 56: return true;
        case 127: return map == NEIRO_SC55 || map == NEIRO_SC55_MAP;
        case 1: case 26: case 49: case 50: case 57: return map == NEIRO_SC88 || map == NEIRO_SC88_PRO;
        case 2: case 9: case 10: case 11: case 27: case 28: case 29: case 30:
        case 52: case 53: case 58: return map == NEIRO_SC88_PRO;
        default: return false;
    }
}

Choice silent(uint8_t reason) { return {nullptr, NEIRO_SILENT, 0, reason}; }
Choice retain(uint8_t reason) { return {nullptr, NEIRO_RETAINED, 0, reason}; }
} // namespace

ToneMap::ToneMap(const Bank &b) : bank(b) {
    // Infer the layout from the loaded file, never its name on disk. A
    // generic bank with only flat variations remains usable as-is.
    mixed = named(b.find(126, 0), "XG") && effectLabel(b.find(126, 0)) &&
            (effectLabel(b.find(64, 0)) || named(b.find(128, 100), "XG"));
    for (const auto &p : b.presets) {
        if (p.bank >= 128 || (p.bank && effectLabel(&p))) continue;
        melodicBanks.set(p.bank);
        if (!firstMelodic) firstMelodic = &p;
    }
}

void ToneMap::configure(const NeiroMappingRule *source, size_t count) {
    if (count > 65536 || (!source && count))
        throw Failure{NEIRO_ERROR_RULE, "Invalid mapping array or count"};
    std::vector<Rule> next;
    next.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        const auto &r = source[i];
        if (r.map > NEIRO_MT32 || r.kind > NEIRO_SFX_KIT || r.variation > 127 ||
            r.program > 127 || r.silent > 1 ||
            (r.kind >= NEIRO_SFX && r.map != NEIRO_XG) ||
            (r.map == NEIRO_MT32 && (r.variation || (r.kind == NEIRO_DRUM && r.program))) ||
            ((r.kind == NEIRO_DRUM || r.kind == NEIRO_SFX_KIT || r.map == NEIRO_GM) && r.variation))
            throw Failure{NEIRO_ERROR_RULE, "Invalid MIDI mapping address", i};
        auto p = r.silent ? nullptr : bank.find(r.bank, r.preset);
        if (!p && !r.silent) throw Failure{NEIRO_ERROR_MISSING_PRESET, "Mapping target not found", i};
        next.push_back({indexFor(r.map, r.kind, r.variation, r.program), unsigned(i), p});
    }
    std::sort(next.begin(), next.end(), [](auto a, auto b) {
        return a.key == b.key ? a.sourceIndex < b.sourceIndex : a.key < b.key;
    });
    for (size_t i = 1; i < next.size(); ++i) {
        if (next[i - 1].key == next[i].key)
            throw Failure{NEIRO_ERROR_DUPLICATE_RULE, "Duplicate MIDI mapping address", next[i].sourceIndex};
    }
    rules.swap(next);
}

const ToneMap::Rule *ToneMap::lookup(unsigned map, unsigned kind, unsigned variation, unsigned pc) const {
    unsigned key = indexFor(map, kind, variation, pc);
    auto it = std::lower_bound(rules.begin(), rules.end(), key,
                               [](auto &r, unsigned k) { return r.key < k; });
    return it != rules.end() && it->key == key ? &*it : nullptr;
}

Choice ToneMap::basic(unsigned pc, uint8_t reason) const {
    auto p = bank.find(0, pc);
    if (!p) p = bank.find(0, 0);
    if (!p) p = firstMelodic;
    return p ? Choice{p, NEIRO_FALLBACK, 0, reason} : silent(reason);
}

Choice ToneMap::gs(const Request &r) const {
    uint8_t b = r.msb, pc = r.program;
    if (r.kind == NEIRO_DRUM) {
        if (!gsKit(r.map, pc)) return retain(NEIRO_UNKNOWN_PROGRAM);
        if (auto p = bank.find(128, pc)) return {p, NEIRO_EXACT};
        return retain(NEIRO_MISSING_PRESET);
    }
    uint8_t reason = NEIRO_NO_SUBSTITUTION;
    if (!gsTone(r.map, b, pc)) {
        // The original SC-55's sub-capitals are groups of eight. An
        // undefined effect is silent. Later models keep the current sound.
        if (r.map != NEIRO_SC55) return retain(NEIRO_UNKNOWN_PROGRAM);
        if (pc >= 120 || b >= 64) return silent(NEIRO_UNKNOWN_PROGRAM);
        b &= 0x78;
        if (!gsTone(r.map, b, pc)) b = 0;
        reason = NEIRO_UNKNOWN_PROGRAM;
        if (auto rule = lookup(r.map, r.kind, b, pc)) return {rule->preset, NEIRO_RULE, b, reason};
    }

    auto p = bank.find(b, pc);
    if ((b == 126 || b == 64 || b == 125) && effectLabel(p)) {
        p = nullptr;
        reason = NEIRO_CONFLICTING_PRESET;
    }
    if (mixed && r.map != NEIRO_SC88_PRO) {
        // These aliases require matching labels. They are approximations,
        // not alternate ROMs. Explicit per-map rules always win.
        if (b == 16 && pc == 0 && named(bank.find(2, 0), "Piano 1d"))
            return {bank.find(2, 0), NEIRO_ALIAS, b};
        if (b == 16 && pc == 4 && r.map == NEIRO_SC55_MAP && named(bank.find(2, 4), "Piano 1v"))
            return {bank.find(2, 4), NEIRO_ALIAS, b};
        if (b == 8 && pc == 3 && named(p, "Honky-tonk 2")) {
            if (r.map == NEIRO_SC88 && named(bank.find(8, 0), "Upright"))
                return {bank.find(8, 0), NEIRO_ALIAS, b};
            if (r.map == NEIRO_SC55_MAP && named(bank.find(0, 3), "Honky"))
                return {bank.find(0, 3), NEIRO_ALIAS, b};
        }
    }
    if (p) return {p, uint8_t(reason ? NEIRO_FALLBACK : NEIRO_EXACT), b, reason};
    if (!reason) reason = NEIRO_MISSING_PRESET;
    if (pc >= 120 && b) return silent(reason);
    if (b) {
        if (auto rule = lookup(r.map, r.kind, 0, pc)) return {rule->preset, NEIRO_RULE, 0, reason};
    }
    return basic(pc, reason);
}

Choice ToneMap::xg(const Request &r, unsigned previousLSB) const {
    uint8_t pc = r.program, b = r.lsb;
    if (r.kind == NEIRO_DRUM) {
        if (auto p = bank.find(127 << 7, pc)) return {p, NEIRO_EXACT};
        // Alternative kits stored after the GS kits in some combined banks.
        constexpr uint8_t programs[] = {0, 8, 16, 24, 25, 32, 40, 48};
        for (unsigned i = 0; i < sizeof(programs); ++i) {
            if (pc == programs[i]) {
                auto kit = bank.find(128, 100 + i);
                if (named(kit, "XG")) return {kit, NEIRO_ALIAS};
                break;
            }
        }
        if (mixed && pc != 1 && std::find(std::begin(programs), std::end(programs), pc) == std::end(programs))
            return retain(NEIRO_UNKNOWN_PROGRAM);
        if (auto p = bank.find(128, pc)) return {p, NEIRO_EXACT};
        return retain(NEIRO_MISSING_PRESET);
    }
    if (r.kind == NEIRO_SFX_KIT) {
        if (auto p = bank.find(126 << 7, pc)) return {p, NEIRO_EXACT};
        auto p = bank.find(126, pc);
        if (p && (effectLabel(p) || named(p, "XG"))) return {p, NEIRO_ALIAS};
        return silent(p ? NEIRO_CONFLICTING_PRESET : NEIRO_MISSING_PRESET);
    }
    if (r.kind == NEIRO_SFX) {
        if (auto p = bank.find((64 << 7) | b, pc)) return {p, NEIRO_EXACT, b};
        if (b) return silent(NEIRO_UNKNOWN_BANK);
        if (mixed && !programs::effects[0].contains(pc)) return silent(NEIRO_UNKNOWN_PROGRAM);
        for (unsigned n : {64, 125}) {
            auto p = bank.find(n, pc);
            if (effectLabel(p)) return {p, NEIRO_ALIAS};
        }
        return silent(NEIRO_MISSING_PRESET);
    }
    const auto *variations = programs::row(programs::mu80, b);
    uint8_t reason = NEIRO_NO_SUBSTITUTION;
    if (b && (mixed ? !variations : !melodicBanks[b])) {
        b = uint8_t(previousLSB);
        variations = programs::row(programs::mu80, b);
        reason = NEIRO_UNKNOWN_BANK;
        if (auto rule = lookup(NEIRO_XG, NEIRO_MELODIC, b, pc)) return {rule->preset, NEIRO_RULE, b, reason};
    }
    auto p = bank.find(b, pc);
    if (b == 64 && pc == 33 && effectLabel(p) && named(bank.find(2, pc), "Jazz Bass"))
        return {bank.find(2, pc), NEIRO_ALIAS, b, reason};
    if (mixed && (!variations || !variations->contains(pc))) {
        if (!reason) reason = NEIRO_UNKNOWN_PROGRAM;
    } else if (b && (effectLabel(p) || (mixed && numbered(p) && gsTone(NEIRO_SC88_PRO, b, pc)))) {
        if (!reason) reason = NEIRO_CONFLICTING_PRESET;
    } else if (p) {
        return {p, uint8_t(reason ? NEIRO_FALLBACK : NEIRO_EXACT), b, reason};
    }
    if (!reason) reason = NEIRO_MISSING_PRESET;
    if (b) {
        if (auto rule = lookup(NEIRO_XG, NEIRO_MELODIC, 0, pc)) return {rule->preset, NEIRO_RULE, 0, reason};
    }
    return basic(pc, reason);
}

Choice ToneMap::resolve(const Request &r, unsigned previousLSB) const {
    // Unused XG MSBs must not inherit a rule for MSB 64. GS percussion
    // ignores a program change when the pending variation is nonzero.
    if (r.kind == NEIRO_SFX && r.msb != 64) return silent(NEIRO_UNUSED_MSB);
    if (r.map >= NEIRO_SC55 && r.map <= NEIRO_SC88_PRO && r.kind == NEIRO_DRUM && r.msb)
        return retain(NEIRO_DRUM_BANK);
    if (auto rule = lookup(r.map, r.kind, r.variation(), r.program))
        return {rule->preset, NEIRO_RULE, r.variation()};
    if (r.map == NEIRO_XG) return xg(r, previousLSB);
    if (r.map == NEIRO_MT32) return mt32(r);
    if (r.map >= NEIRO_SC55 && r.map <= NEIRO_SC88_PRO) return gs(r);
    if (r.kind == NEIRO_DRUM) {
        if (auto p = bank.find(128, r.program)) return {p, NEIRO_EXACT};
        if (auto p = bank.find(128, 0)) return {p, NEIRO_FALLBACK, 0, NEIRO_MISSING_PRESET};
        return silent(NEIRO_MISSING_PRESET);
    }
    auto p = bank.find(r.msb, r.program);
    if (!p && !r.msb && r.lsb) p = bank.find(r.lsb, r.program);
    if (p) return {p, NEIRO_EXACT, r.msb};
    return basic(r.program);
}

} // namespace neiro
