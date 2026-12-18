// SPDX-License-Identifier: MIT
// Stress the public C API with multiple concurrent senders and one renderer.
#include "NeiroCore.h"
#include <array>
#include <atomic>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <thread>

static void exercise(const char *path, bool fixed) {
    auto *source = neiro_bank_open(path, nullptr, 0);
    assert(source);
    NeiroPresetAddress preset{};
    auto *ready = neiro_bank_prepare(source, &preset, 1, 256u << 20, nullptr);
    neiro_bank_free(source);
    assert(ready);
    auto *synth = neiro_synth_create(ready, 48000, 64);
    neiro_bank_free(ready);
    assert(synth);
    auto *live = neiro_live_create(synth, fixed ? &preset : nullptr, nullptr);
    assert(live);
    assert(!neiro_live_send_sysex(live, 0, nullptr, 0, 0));
    static constexpr uint8_t gm[] = {0xf0, 0x7e, 0x7f, 9, 1, 0xf7};
    assert(!neiro_live_send_sysex(live, 2, gm, sizeof(gm), 0));
    if (fixed) assert(!neiro_live_send_sysex(live, 0, gm, sizeof(gm), 0));

    constexpr size_t producers = 4, rounds = 500;
    std::array<std::thread, producers> threads;
    std::array<std::atomic<size_t>, producers> published{};
    std::atomic<size_t> consumed{0};
    for (size_t id = 0; id < producers; ++id) {
        published[id].store(0);
        auto *input = neiro_live_retain(live);
        threads[id] = std::thread([&, id, input] {
            const unsigned port = id / 2, channel = id % 2;
            std::array<uint8_t, 1026> sysex{};
            sysex[0] = 0xf0;
            sysex[1] = 0x7d; // Non-commercial, ignored after assembly.
            sysex.back() = 0xf7;
            for (size_t i = 0; i < rounds; ++i) {
                // Keep at most one batch from each sender outstanding. The
                // host waits only in this test, never in library callbacks.
                while (consumed.load(std::memory_order_acquire) < i) std::this_thread::yield();
                auto send = [&](unsigned status, unsigned a, unsigned b) {
                    assert(neiro_live_send(input, port, status + channel, a, b, 0));
                };
                const int note = 36 + (i + id) % 56;
                send(0x90, note, 117);
                if (!fixed) {
                    sysex[2] = id;
                    sysex[3] = i & 127;
                    // Four senders can each reserve 171 packets at once.
                    assert(neiro_live_send_sysex(input, port, sysex.data(), sysex.size(), 0));
                }
                for (unsigned k = 0; k < 16; ++k) {
                    send(0xb0, 1, k + id);
                    send(0xe0, (i + k) % 128, 50 + k);
                }
                send(0xb0, 120, 0);
                published[id].store(i + 1, std::memory_order_release);
            }
            neiro_live_free(input);
        });
    }
    float pcm[128];
    auto render = [&] {
        neiro_live_render(live, pcm, 64, 0);
        for (float x : pcm) assert(std::isfinite(x));
    };
    for (size_t i = 0; i < rounds; ++i) {
        for (auto &done : published) {
            while (done.load(std::memory_order_acquire) <= i) {
                render();
                std::this_thread::yield();
            }
        }
        render();
        for (float x : pcm) assert(x == 0); // Each producer finished with All Sound Off.
        consumed.store(i + 1, std::memory_order_release);
    }
    for (auto &thread : threads) thread.join();
    assert(neiro_live_overruns(live) == 0);
    assert(neiro_live_send(live, 0, 0x90, 69, 127, 0));
    render();
    neiro_live_panic(live);
    render();
    for (float x : pcm) assert(x == 0);
    neiro_live_free(live);
    std::printf("Four concurrent producers, 68000 channel messages and %d SysEx messages, "
                "no overrun or hanging voice\n", fixed ? 0 : 2000);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    exercise(argv[1], true);
    exercise(argv[1], false);
}
