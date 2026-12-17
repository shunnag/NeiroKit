// SPDX-License-Identifier: MIT
#pragma once

#include "NeiroCore.h"
#include <array>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace neiro {

// The indices are sfGenerator numbers from SoundFont 2.04 section 8.1.
enum Generator {
    startOffset = 0, endOffset, loopStartOffset, loopEndOffset, startCoarse,
    modLFOPitch, vibLFOPitch, modEnvPitch, filterCutoff, filterQ,
    modLFOFilter, modEnvFilter, endCoarse, modLFOVolume,
    chorus = 15, reverb, pan,
    modLFODelay = 21, modLFOFrequency, vibLFODelay, vibLFOFrequency,
    modDelay, modAttack, modHold, modDecay, modSustain, modRelease, modKeyHold, modKeyDecay,
    volDelay, volAttack, volHold, volDecay, volSustain, volRelease, volKeyHold, volKeyDecay,
    instrument, keyRange = 43, velRange, loopStartCoarse, forcedKey, forcedVelocity,
    attenuation, loopEndCoarse = 50, coarseTune, fineTune, sampleID, modes,
    scaleTuning = 56, exclusiveClass, rootKey, generatorCount
};

struct Modulator {
    uint16_t source, destination;
    int16_t amount;
    uint16_t amountSource, transform;

    bool matches(const Modulator &m) const {
        return source == m.source && destination == m.destination &&
               amountSource == m.amountSource && transform == m.transform;
    }
};

inline constexpr Modulator defaultModulators[] = {
    {0x0502, attenuation, 960, 0, 0}, {0x0102, filterCutoff, -2400, 0, 0},
    {0x000d, vibLFOPitch, 50, 0, 0},  {0x0081, vibLFOPitch, 50, 0, 0},
    {0x0587, attenuation, 960, 0, 0}, {0x028a, pan, 1000, 0, 0},
    {0x058b, attenuation, 960, 0, 0}, {0x00db, reverb, 200, 0, 0},
    {0x00dd, chorus, 200, 0, 0},      {0x020e, fineTune, 12700, 0x0010, 0},
};

static_assert(std::size(defaultModulators) <= 16);

struct Region {
    uint8_t lowKey = 0, highKey = 127, lowVelocity = 0, highVelocity = 127;
    uint32_t begin = 0, end = 0, loopBegin = 0, loopEnd = 0, sampleRate = 0;
    int correction = 0;
    std::array<int, generatorCount> gen{};
    // Retain SF2 defaults by reference, with one bit for each unmodified
    // route. Only user-defined routes need per-region storage.
    uint16_t defaultMask = 0;
    std::vector<Modulator> modulators;
    // For a prepared bank this points to the first sample of this region.
    // Preserve the original SF2 indices and thus fractional pitch rounding.
    const float *pcm = nullptr;
};

struct Preset {
    std::string name;
    uint16_t bank, program;
    std::vector<Region> regions;

    // Prepared multisamples can have hundreds of regions. Intersect the
    // matching key and velocity bits without scanning their generator data.
    struct Group { std::array<uint64_t, 128> keys{}, velocities{}; };
    std::vector<Group> groups{};

    template<class Start>
    void play(int key, int velocity, Start start) const {
        if (groups.empty()) {
            for (const auto &r : regions) {
                if (key < r.lowKey || key > r.highKey ||
                    velocity < r.lowVelocity || velocity > r.highVelocity) continue;
                if (!start(r)) return;
            }
            return;
        }
        size_t offset = 0;
        for (const auto &g : groups) {
            uint64_t bits = g.keys[key] & g.velocities[velocity];
            while (bits) {
                if (!start(regions[offset + __builtin_ctzll(bits)])) return;
                bits &= bits - 1;
            }
            offset += 64;
        }
    }
};

class BankBytes {
public:
    BankBytes() = default;
    BankBytes(int fd, unsigned storage);
    BankBytes(const void *source, size_t size);
    ~BankBytes();
    BankBytes(const BankBytes &) = delete;
    BankBytes &operator=(const BankBytes &) = delete;

    const uint8_t *bytes = nullptr;
    size_t length = 0;
private:
    std::unique_ptr<uint8_t[]> copy;
};

struct Bank {
    Bank(int fd, unsigned storage) : file(fd, storage) { parse(); }
    Bank(const void *source, size_t size) : file(source, size) { parse(); }
    Bank(const Bank &source, const NeiroPresetAddress *list, size_t count, size_t maxBytes);
    const Preset *find(unsigned bank, unsigned program) const;
    float sample(const Region &region, size_t index) const {
        if (region.pcm) return region.pcm[index - region.begin];
        // Both Apple targets are little endian. A two-byte copy is safe
        // for unaligned chunks and vectorizes to signed halfword loads.
        int16_t value;
        std::memcpy(&value, high + index * 2, sizeof value);
        return (value * 256 + (low ? low[index] : 0)) * (1.0f / 8388608.0f);
    }

    BankBytes file;
    unsigned bitDepth = 16;
    std::vector<float> decoded;
    const uint8_t *high = nullptr, *low = nullptr;
    std::string name;
    std::vector<Preset> presets;
private:
    void parse();
};

} // namespace neiro

struct NeiroBank {
    std::shared_ptr<const neiro::Bank> data;
};
