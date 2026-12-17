// SPDX-License-Identifier: MIT
#include "Bank.hpp"
#include "Diagnostic.hpp"
#include <algorithm>

namespace neiro {

Bank::Bank(const Bank &source, const NeiroPresetAddress *list, size_t count, size_t maxBytes)
    : bitDepth(source.bitDepth), name(source.name) {
    if (!list || !count || count > 65536 || !maxBytes)
        throw Failure{NEIRO_ERROR_ARGUMENT, "Expected 1-65536 presets and a positive PCM byte limit"};

    // The original preset array is ordered by bank/program. Sorting pointers
    // into that array keeps the same order and avoids duplicating instruments.
    std::vector<const Preset *> selected;
    selected.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        auto *p = source.find(list[i].bank, list[i].program);
        if (!p) throw Failure{NEIRO_ERROR_MISSING_PRESET, "Selected preset not found"};
        selected.push_back(p);
    }
    std::sort(selected.begin(), selected.end());
    selected.erase(std::unique(selected.begin(), selected.end()), selected.end());
    presets.reserve(selected.size());
    std::vector<Region *> ranges;
    for (auto *preset : selected) {
        auto &copy = presets.emplace_back(*preset);
        if (copy.regions.size() >= 32 && copy.groups.empty()) {
            copy.groups.resize((copy.regions.size() + 63) / 64);
            for (size_t i = 0; i < copy.regions.size(); ++i) {
                const auto &r = copy.regions[i];
                auto &g = copy.groups[i / 64];
                const uint64_t bit = uint64_t(1) << (i % 64);
                for (int k = r.lowKey; k <= r.highKey; ++k) g.keys[k] |= bit;
                for (int v = r.lowVelocity; v <= r.highVelocity; ++v) g.velocities[v] |= bit;
            }
        }
        for (auto &region : copy.regions) ranges.push_back(&region);
    }
    std::sort(ranges.begin(), ranges.end(), [](auto *a, auto *b) { return a->begin < b->begin; });

    // Compute the exact union before allocating sample memory. An SF2 can
    // reuse a waveform in many velocity layers, or use only part of it.
    size_t points = 0;
    uint32_t end = 0;
    for (auto *r : ranges) {
        if (r->end > end) {
            points += r->end - std::max(end, r->begin);
            end = r->end;
        }
    }
    if (points > maxBytes / sizeof(float))
        throw Failure{NEIRO_ERROR_OUT_OF_MEMORY, "Selected presets exceed the PCM byte limit"};

    decoded.resize(points);
    size_t filled = 0;
    end = 0;
    for (auto *r : ranges) {
        end = std::max(end, r->begin);
        size_t offset = filled - (end - r->begin);
        // Until reassignment, the copied region still addresses its source.
        for (; end < r->end; ++end) decoded[filled++] = source.sample(*r, end);
        r->pcm = decoded.data() + offset;
    }
}

} // namespace neiro

NeiroBank *neiro_bank_prepare(const NeiroBank *source, const NeiroPresetAddress *list,
                              size_t count, size_t maxBytes, NeiroErrorInfo *info) {
    return neiro::attempt<NeiroBank *>(info, nullptr, [&] {
        if (!source) throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Missing source bank"};
        return new NeiroBank{std::make_shared<neiro::Bank>(*source->data, list, count, maxBytes)};
    });
}

size_t neiro_bank_prepared_bytes(const NeiroBank *bank) {
    return bank ? bank->data->decoded.size() * sizeof(float) : 0;
}
