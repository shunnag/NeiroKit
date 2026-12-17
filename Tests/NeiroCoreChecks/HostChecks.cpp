// SPDX-License-Identifier: MIT
// Test-only executable. These checks exercise conditions not reachable from
// the public API without exhausting real memory or changing the test process.
#include "Synth.hpp"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <new>
#include <vector>

static thread_local bool rejectNextAllocation;

void *operator new(std::size_t count) {
    if (rejectNextAllocation) {
        rejectNextAllocation = false;
        throw std::bad_alloc();
    }
    if (auto p = std::malloc(count ? count : 1)) return p;
    throw std::bad_alloc();
}

void operator delete(void *p) noexcept { std::free(p); }
void operator delete(void *p, std::size_t) noexcept { std::free(p); }

static void checkIntegerMix(const NeiroBank *bank) {
    auto *ref = neiro_synth_create(bank, 44000, 8);
    auto *s = neiro_synth_create(bank, 44000, 8);
    assert(ref && s);
    const uint8_t note[] = {0x90, 69, 127};
    for (auto *synth : {ref, s}) neiro_synth_send(synth, note, sizeof note);
    using Values = std::numeric_limits<float>;
    for (float gain : {1.f, 16.f, 300000.f, Values::max(), Values::quiet_NaN(), Values::infinity()}) {
        ref->gain = s->gain = gain;
        for (size_t frames : {1, 4, 13, 63, 64, 77}) {
            float raw[154];
            int32_t mixed[154];
            auto initial = [](size_t i) { return i % 3 == 0 ? 17000001 : i % 3 == 1 ? INT32_MIN + 1 : INT32_MAX - 1; };
            for (size_t i = 0; i < frames * 2; ++i) mixed[i] = initial(i);
            neiro_synth_render(ref, raw, frames);
            neiro_synth_mix_i32(s, mixed, frames);
            for (size_t i = 0; i < frames * 2; ++i) {
                double x = initial(i);
                if (!std::isnan(raw[i])) x += std::round(raw[i] * 32768.);
                assert(mixed[i] == int32_t(std::clamp(x, double(INT32_MIN), double(INT32_MAX))));
            }
        }
    }
    neiro_synth_free(s);
    neiro_synth_free(ref);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    NeiroErrorInfo info{};
    rejectNextAllocation = true;
    assert(!neiro_bank_open_ex(argv[1], NEIRO_BANK_COPY, &info));
    assert(info.code == NEIRO_ERROR_OUT_OF_MEMORY);
    auto bank = neiro_bank_open_ex(argv[1], NEIRO_BANK_COPY, &info);
    assert(bank && info.code == NEIRO_OK);
    checkIntegerMix(bank);
    rejectNextAllocation = true;
    assert(!neiro_synth_create_ex(bank, 44000, 8, &info));
    assert(info.code == NEIRO_ERROR_OUT_OF_MEMORY);
    auto synth = neiro_synth_create_ex(bank, 44000, 8, &info);
    assert(synth && info.code == NEIRO_OK);
    assert(!neiro_live_create(synth, nullptr, &info));
    assert(info.code == NEIRO_ERROR_ARGUMENT);
    NeiroPresetAddress preset{};
    rejectNextAllocation = true;
    assert(!neiro_bank_prepare(bank, &preset, 1, 4096, &info));
    assert(info.code == NEIRO_ERROR_OUT_OF_MEMORY);
    auto *ready = neiro_bank_prepare(bank, &preset, 1, 4096, &info);
    assert(ready);
    auto *owned = neiro_synth_create(ready, 48000, 32);
    neiro_bank_free(ready);
    assert(owned);
    NeiroPresetAddress missing{1, 9};
    assert(!neiro_live_create(owned, &missing, &info));
    assert(info.code == NEIRO_ERROR_MISSING_PRESET);
    auto *live = neiro_live_create(owned, &preset, &info);
    assert(live);
    // The first event, a wrapped sample, controller updates, and panic all
    // run with the C++ allocator set to reject its next allocation.
    float stereo[256]{};
    rejectNextAllocation = true;
    assert(neiro_live_send(live, 0, 0x90, 69, 127, 1));
    for (unsigned i = 0; i < 20; ++i) {
        assert(neiro_live_send(live, 0, 0xe0, i, 66, 1));
        neiro_live_render(live, stereo, 128, 1);
    }
    assert(neiro_live_send(live, 0, 0x80, 69, 0, 1));
    neiro_live_render(live, stereo, 128, 1);
    neiro_live_panic(live);
    neiro_live_render_planar(live, stereo, stereo + 128, 128, 1);
    assert(rejectNextAllocation);
    rejectNextAllocation = false;
    neiro_live_free(live);
    neiro_bank_free(bank);

    const uint8_t note[] = {0xb0, 7, 127, 0x90, 69, 127};
    neiro_synth_send(synth, note, sizeof note);
    NeiroMappingRule rule{};
    rejectNextAllocation = true;
    assert(!neiro_synth_configure_ex(synth, NEIRO_GM, 0, &rule, 1, &info));
    assert(info.code == NEIRO_ERROR_OUT_OF_MEMORY && info.rule_index == SIZE_MAX);
    assert(neiro_synth_active_voices(synth) == 1);

    std::vector<uint8_t> state(neiro_synth_snapshot_size(synth));
    rejectNextAllocation = true;
    assert(!neiro_synth_snapshot(synth, state.data(), state.size()));
    assert(neiro_synth_active_voices(synth) == 1);
    assert(neiro_synth_snapshot(synth, state.data(), state.size()) == state.size());
    rejectNextAllocation = true;
    assert(!neiro_synth_restore(synth, state.data(), state.size()));
    assert(neiro_synth_active_voices(synth) == 1);

    // At the sample's native rate, frame 25 is the positive peak.
    float block[50];
    neiro_synth_render(synth, block, 25);
    int32_t mix[2] = {123, -456};
    neiro_synth_mix_i32(synth, mix, 1);
    assert(std::abs(mix[0] - 123 - 5793) <= 1);
    assert(std::abs(mix[1] + 456 - 5793) <= 1);
    auto left = mix[0], right = mix[1];
    synth->gain = std::numeric_limits<float>::quiet_NaN();
    neiro_synth_mix_i32(synth, mix, 1);
    assert(mix[0] == left && mix[1] == right);
    synth->gain = std::numeric_limits<float>::infinity();
    neiro_synth_mix_i32(synth, mix, 1);
    assert(mix[0] == INT32_MAX && mix[1] == INT32_MAX);
    synth->gain = -std::numeric_limits<float>::infinity();
    neiro_synth_mix_i32(synth, mix, 1);
    assert(mix[0] == INT32_MIN && mix[1] == INT32_MIN);
    neiro_synth_free(synth);
    std::puts("Allocation failures, reference level and non-finite mixer contributions passed");
}
