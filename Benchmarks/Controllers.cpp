// SPDX-License-Identifier: MIT
// Cost of dense, timestamped input on held chord voices. Use without a device.
#include "NeiroCore.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mach/mach_time.h>
#include <numeric>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;
constexpr unsigned rate = 96000, frames = 64, blocks = 3000;
constexpr double budget = 1e6 * frames / rate;

void check(bool condition) { if (!condition) std::abort(); }

void run(NeiroLive *live, int load, unsigned notes) {
    float pcm[frames * 2];
    mach_timebase_info_data_t base{};
    check(!mach_timebase_info(&base));
    const auto time = [&](uint64_t frame) {
        return 1000000 + uint64_t(std::round(frame * 1e9 * base.denom / (rate * double(base.numer))));
    };
    neiro_live_panic(live);
    for (unsigned i = 0; i < notes; ++i) check(neiro_live_send(live, 0, 0x90, 32 + i, 115, 0));
    neiro_live_render(live, pcm, frames, time(0));
    std::vector<double> times(blocks);
    uint64_t hash = 14695981039346656037ull;
    for (unsigned i = 0; i < blocks; ++i) {
        const uint64_t first = (i + 1) * frames;
        for (int j = 0; j < std::abs(load); ++j) {
            // Positive numbers are coincident messages. A negative count
            // spreads the same sequence across distinct frame offsets.
            auto tick = time(first + (load < 0 ? j * frames / -load : 0));
            switch (j % 4) {
                case 0: check(neiro_live_send(live, 0, 0xe0, i & 127, 32 + (i + j) % 64, tick)); break;
                case 1: check(neiro_live_send(live, 0, 0xd0, (i + j) % 128, 0, tick)); break;
                case 2: check(neiro_live_send(live, 0, 0xb0, 1, (i + j) % 128, tick)); break;
                case 3: check(neiro_live_send(live, 0, 0xb0, 11, 32 + (i + j) % 96, tick)); break;
            }
        }
        if (i % 50 == 0) check(neiro_live_send(live, 0, 0xb0, 64, i % 100 ? 127 : 0, time(first + 7)));
        auto start = Clock::now();
        neiro_live_render(live, pcm, frames, time(first));
        times[i] = std::chrono::duration<double, std::micro>(Clock::now() - start).count();
        for (float x : pcm) {
            check(std::isfinite(x));
            uint32_t u;
            std::memcpy(&u, &x, sizeof u);
            hash = (hash ^ u) * 1099511628211ull;
        }
    }
    std::sort(times.begin(), times.end());
    const auto late = times.end() - std::upper_bound(times.begin(), times.end(), budget);
    const auto total = std::accumulate(times.begin(), times.end(), 0.0);
    std::printf("%u,%d,%.2f,%.2f,%.2f,%.2f,%td,%llu,%016llx\n", notes, load,
                times[blocks/2], times[blocks*99/100], times.back(), 100 * total / (budget * blocks),
                late, (unsigned long long)neiro_live_overruns(live), (unsigned long long)hash);
    std::fflush(stdout);
}
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    NeiroPresetAddress piano{0, 0};
    NeiroErrorInfo info{};
    auto *bank = neiro_bank_open_ex(argv[1], NEIRO_BANK_MAPPED, &info);
    if (!bank) { std::fprintf(stderr, "%s\n", info.message); return 1; }
    auto *prepared = neiro_bank_prepare(bank, &piano, 1, 256U << 20, &info);
    neiro_bank_free(bank);
    if (!prepared) { std::fprintf(stderr, "%s\n", info.message); return 1; }
    auto *synth = neiro_synth_create(prepared, rate, 128);
    neiro_bank_free(prepared);
    auto *live = neiro_live_create(synth, &piano, nullptr);
    if (!live) { neiro_synth_free(synth); return 1; }
    std::puts("keys,events,p50_us,p99_us,max_us,load_pct,late,overruns,pcm_hash");
    for (unsigned notes : {16, 64}) for (int n : {0, 1, 4, 16, 256, -4}) run(live, n, notes);
    bool overflow = neiro_live_overruns(live) != 0;
    neiro_live_free(live);
    return overflow ? 1 : 0;
}
