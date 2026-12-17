// SPDX-License-Identifier: MIT
// Local parity sweep. Select one preset at a time, never write sample data.
// The 0.5.2 comparison build uses only the original public C ABI.
#include "NeiroCore.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;

bool play(NeiroSynth *synth, uint16_t bank, uint16_t program, uint64_t &hash) {
    neiro_synth_reset(synth);
    if (!neiro_synth_select(synth, 0, bank, program)) return false;
    std::array<float, 256> pcm;
    for (int block = 0; block < 56; ++block) {
        if (block % 8 == 0) {
            const uint8_t key = (bank == 128 ? 35 : 48) + block / 2;
            const uint8_t velocity = 29 + block * 2;
            uint8_t on[] = {0x90, key, velocity};
            neiro_synth_send(synth, on, sizeof on);
        }
        if (block == 12 || block == 34) {
            uint8_t controls[] = {0xb0, 1, 63, 7, 99, 10, 72, 11, 117, 91, 70, 93, 32,
                                  0xd0, 25, 0xe0, 1, uint8_t(block == 12 ? 74 : 64)};
            neiro_synth_send(synth, controls, sizeof controls);
        }
        if (block == 50) neiro_synth_release_notes(synth);
        const size_t frames = std::array<size_t, 4>{32, 64, 128, 49}[block % 4];
        neiro_synth_render(synth, pcm.data(), frames);
        for (size_t i = 0; i < frames * 2; ++i) {
            if (!std::isfinite(pcm[i])) return false;
            uint32_t bits;
            std::memcpy(&bits, &pcm[i], sizeof bits);
            hash = (hash ^ bits) * 1099511628211ull;
        }
    }
    return true;
}
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    auto *source = neiro_bank_open(argv[1], nullptr, 0);
    if (!source) return 1;
    const auto count = neiro_bank_preset_count(source);
    uint64_t hash = 14695981039346656037ull;
#ifdef NEIRO_BENCH_PREPARE
    std::vector<double> prep;
    size_t largest = 0;
#else
    auto *synth = neiro_synth_create(source, 48000, 64);
    if (!synth) return 1;
#endif
    for (size_t i = 0; i < count; ++i) {
        uint16_t bank = 0, program = 0;
        if (!neiro_bank_preset(source, i, &bank, &program)) return 1;
#ifdef NEIRO_BENCH_PREPARE
        NeiroPresetAddress address{bank, program};
        NeiroErrorInfo error{};
        auto start = Clock::now();
        auto *ready = neiro_bank_prepare(source, &address, 1, 256U << 20, &error);
        if (!ready) { std::fprintf(stderr, "%u/%u: %s\n", bank, program, error.message); return 1; }
        prep.push_back(std::chrono::duration<double, std::milli>(Clock::now() - start).count());
        largest = std::max(largest, neiro_bank_prepared_bytes(ready));
        auto *synth = neiro_synth_create(ready, 48000, 64);
        neiro_bank_free(ready);
        if (!synth) return 1;
#endif
        if (!play(synth, bank, program, hash)) return 1;
#ifdef NEIRO_BENCH_PREPARE
        neiro_synth_free(synth);
#endif
    }
#ifdef NEIRO_BENCH_PREPARE
    std::sort(prep.begin(), prep.end());
    if (count) std::fprintf(stderr, "Prepare p50 %.3f ms, p99 %.3f ms, max PCM %zu bytes\n",
                            prep[count/2], prep[count * 99 / 100], largest);
#else
    neiro_synth_free(synth);
#endif
    neiro_bank_free(source);
    std::printf("%zu presets, combined PCM hash %016llx\n", count, (unsigned long long)hash);
}
