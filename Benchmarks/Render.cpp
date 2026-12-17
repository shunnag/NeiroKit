// SPDX-License-Identifier: MIT
// Use the same program, bank and compiler flags to compare two library versions.
#include "NeiroCore.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <numeric>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;
constexpr unsigned rate = 48000;

void run(NeiroSynth *s, unsigned keys, unsigned frames, unsigned seconds) {
    neiro_synth_reset(s);
    std::vector<float> left(frames), right(frames);
    std::vector<double> times(rate * seconds / frames);
    const double budget = frames * 1e6 / rate;
    for (unsigned c = 0; c < 8; ++c) {
        uint8_t controls[] = {uint8_t(0xb0 + c), 91, 50, 93, 20, 1, 39};
        neiro_synth_send(s, controls, sizeof controls);
    }
    // Separate cold first chord from the distribution of sustained playing.
    auto start = Clock::now();
    for (unsigned i = 0; i < keys; ++i) {
        uint8_t note[] = {uint8_t(0x90 + i % 8), uint8_t(36 + i % 64), 100};
        neiro_synth_send(s, note, sizeof note);
    }
    neiro_synth_render_planar(s, left.data(), right.data(), frames);
    const auto first = std::chrono::duration<double, std::micro>(Clock::now() - start).count();
    const size_t voices = neiro_synth_active_voices(s);
    uint64_t hash = 14695981039346656037ull;
    double peak = 0;
    size_t late = 0;
    // Include the first chord in the hash. Never time validation or hashing.
    const auto validate = [&] {
        for (auto *channel : {&left, &right}) for (float x : *channel) {
            if (!std::isfinite(x)) std::abort();
            peak = std::max(peak, std::abs(double(x)));
            uint32_t bits;
            std::memcpy(&bits, &x, sizeof bits);
            hash = (hash ^ bits) * 1099511628211ull;
        }
    };
    validate();
    for (double &time : times) {
        start = Clock::now();
        neiro_synth_render_planar(s, left.data(), right.data(), frames);
        time = std::chrono::duration<double, std::micro>(Clock::now() - start).count();
        if (time > budget) ++late;
        validate();
    }
    std::sort(times.begin(), times.end());
    const double total = std::accumulate(times.begin(), times.end(), 0.0);
    std::printf("%u,%u,%zu,%zu,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%zu,%.6f,%016llx\n",
                frames, keys, voices, times.size(), first, times[times.size()/2],
                times[times.size()*95/100], times[times.size()*99/100], times.back(),
                100 * total / (times.size() * budget), late, peak, (unsigned long long)hash);
    std::fflush(stdout);
}
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4) return 2;
    unsigned frames = argc > 2 ? std::atoi(argv[2]) : 64;
    unsigned seconds = argc > 3 ? std::atoi(argv[3]) : 4;
    if (!frames || frames > 4096 || !seconds || seconds > 60) return 2;
    char error[256]{};
    auto *bank = neiro_bank_open(argv[1], error, sizeof error);
    if (!bank) { std::fprintf(stderr, "%s\n", error); return 1; }
#ifdef NEIRO_BENCH_PREPARE
    NeiroPresetAddress preset{0, 0};
    NeiroErrorInfo info{};
    auto start = Clock::now();
    auto *prepared = neiro_bank_prepare(bank, &preset, 1, 256u << 20, &info);
    neiro_bank_free(bank);
    if (!prepared) { std::fprintf(stderr, "%s\n", info.message); return 1; }
    auto ms = std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    std::fprintf(stderr, "Prepared %u/%u in %.2f ms (%zu bytes)\n", preset.bank, preset.program,
                 ms, neiro_bank_prepared_bytes(prepared));
    bank = prepared;
#endif
    auto *s = neiro_synth_create(bank, rate, 256);
    neiro_bank_free(bank);
    if (!s) return 1;
    std::puts("frames,keys,voices,blocks,first_us,p50_us,p95_us,p99_us,max_us,load_pct,late,peak,pcm_hash");
    for (unsigned keys : {0, 1, 8, 16, 32, 64}) run(s, keys, frames, seconds);
    neiro_synth_free(s);
}
