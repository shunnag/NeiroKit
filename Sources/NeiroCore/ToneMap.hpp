// SPDX-License-Identifier: MIT
#pragma once

#include "Bank.hpp"
#include <bitset>

namespace neiro {

struct Request {
    uint8_t map, kind, msb, lsb, program;
    uint8_t variation() const {
        if (kind == NEIRO_DRUM || kind == NEIRO_SFX_KIT || map == NEIRO_MT32) return 0;
        return map == NEIRO_XG ? lsb : msb;
    }
};

struct Choice {
    const Preset *preset;
    uint8_t resolution;
    uint8_t variation = 0;
    uint8_t reason = NEIRO_NO_SUBSTITUTION;
};

// The wire protocol determines the meaning of an address. A user override
// or a lookup in this particular SF2 determines the actual sample preset.
class ToneMap {
    const Bank &bank;
    struct Rule { unsigned key, sourceIndex; const Preset *preset; };
    std::vector<Rule> rules;
    const Preset *firstMelodic = nullptr;
    std::bitset<128> melodicBanks;
    bool mixed;
    Choice gs(const Request &r) const;
    Choice mt32(const Request &r) const;
    Choice xg(const Request &r, unsigned previousLSB) const;
    Choice basic(unsigned pc, uint8_t reason = NEIRO_MISSING_PRESET) const;
    const Rule *lookup(unsigned map, unsigned kind, unsigned variation, unsigned pc) const;
public:
    explicit ToneMap(const Bank &bank);
    void configure(const NeiroMappingRule *source, size_t count);
    Choice resolve(const Request &r, unsigned previousLSB) const;
};

} // namespace neiro
