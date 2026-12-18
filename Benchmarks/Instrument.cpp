// SPDX-License-Identifier: MIT
// Compare the work a live instrument performs for the same MIDI input,
// including event handling. No audio device, hardware changes or recording.
#include "NeiroCore.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <initializer_list>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <vector>

namespace {
void check(bool condition, const char *message) {
    if (!condition) { std::fprintf(stderr, "%s\n", message); std::exit(1); }
}

uint64_t threadNanoseconds() {
#if defined(__x86_64__)
    // Under translation CLOCK_THREAD_CPUTIME_ID can scale native thread
    // ticks using the translated timebase. Read the kernel's converted
    // user and system times instead. Only sampled twice per performance.
    thread_basic_info_data_t info{};
    mach_msg_type_number_t size = THREAD_BASIC_INFO_COUNT;
    auto thread = pthread_mach_thread_np(pthread_self());
    check(thread_info(thread, THREAD_BASIC_INFO, reinterpret_cast<thread_info_t>(&info), &size) == KERN_SUCCESS,
          "Thread CPU time unavailable");
    return (uint64_t(info.user_time.seconds) + info.system_time.seconds) * 1'000'000'000ULL +
           (info.user_time.microseconds + info.system_time.microseconds) * 1'000ULL;
#else
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
#endif
}

struct Message {
    uint64_t tick;
    uint8_t status, a, b;
};

struct Block {
    uint64_t tick;
    size_t end;
};

struct Part {
    const char *name;
    unsigned keys;
    bool controls = false, effects = false;
    int room = -1, chorus = -1;
    bool chain = false, pressure = true;
};

struct Timeline {
    std::vector<Message> messages;
    std::vector<Block> blocks;
    double nsPerTick;

    Timeline(Part part, unsigned rate, unsigned frames, unsigned seconds) {
        mach_timebase_info_data_t base{};
        check(!mach_timebase_info(&base), "Clock conversion unavailable");
        nsPerTick = double(base.numer) / base.denom;
        auto tick = [&](unsigned frame) {
            return 1'000'000'000ULL + uint64_t(std::llround(frame * 1e9 / (rate * nsPerTick)));
        };
        const unsigned total = rate * seconds;
        auto event = [&](unsigned frame, uint8_t status, uint8_t a, uint8_t b) {
            if (frame < total) messages.push_back({tick(frame), status, a, b});
        };
        if (part.effects) {
            event(0, 0xb0, 91, 64);
            event(0, 0xb0, 93, 40);
        }
        if (part.room >= 0) event(0, 0xb0, 91, uint8_t(part.room));
        if (part.chorus >= 0) event(0, 0xb0, 93, uint8_t(part.chorus));
        if (part.keys) {
            const unsigned beat = part.keys == 8 ? rate / 3 : rate;
            for (unsigned start = 0, n = 0; start < total; start += beat, ++n) {
                if (part.keys == 8) event(start, 0xb0, 64, n % 3 == 2 ? 0 : 127);
                for (unsigned k = 0; k < part.keys; ++k) {
                    uint8_t key = part.keys == 1 ? 69 : part.keys == 8 ? 43 + n % 8 + 4 * k : 32 + k;
                    event(start, 0x90, key, 115);
                    event(start + beat * 4 / 5, 0x80, key, 0);
                }
            }
        }
        if (part.controls) {
            for (unsigned i = 0, t = 0; t < total; ++i, t += rate / 200) {
                event(t, 0xe0, i % 128, 60 + i % 8);
                event(t, 0xb0, 1, i % 80);
                if (part.pressure) event(t, 0xd0, i % 112, 0);
                event(t + 9, 0xb0, 11, 64 + i % 64);
            }
        }
        std::stable_sort(messages.begin(), messages.end(),
                         [](const Message &a, const Message &b) { return a.tick < b.tick; });
        size_t end = 0;
        for (unsigned frame = 0; frame < total; frame += frames) {
            const auto limit = tick(frame + frames);
            while (end < messages.size() && messages[end].tick < limit) ++end;
            blocks.push_back({tick(frame), end});
        }
    }
};

void measure(NeiroLive *live, Part part, unsigned rate, unsigned frames, unsigned seconds) {
    const Timeline line(part, rate, frames, seconds);
    const size_t count = line.blocks.size();
    const double budget = frames * 1e6 / rate;
    std::vector<float> l(frames), r(frames);
    std::vector<double> wall(count);
    uint64_t hash = 14695981039346656037ull;
    long onset = -1;
    auto render = [&](const Block &block, size_t &index) {
        while (index < block.end) {
            const auto &m = line.messages[index++];
            check(neiro_live_send(live, 0, m.status, m.a, m.b, m.tick), "MIDI input overrun");
        }
        neiro_live_render_planar(live, l.data(), r.data(), frames, block.tick);
    };
    auto reset = [&] {
        neiro_live_panic(live);
        auto parameter = [&](std::initializer_list<uint8_t> body) {
#if NEIRO_VERSION_MAJOR > 0 || NEIRO_VERSION_MINOR >= 9
            std::vector<uint8_t> msg{0xf0, 0x43, 0x10, 0x4c};
            msg.insert(msg.end(), body);
            msg.push_back(0xf7);
            check(neiro_live_send_sysex(live, 0, msg.data(), msg.size(), 0), "XG setup failed");
#else
            // The generated-bank comparison also builds this driver against
            // 0.6.0. Its standard workloads never send live SysEx.
            (void)body;
            check(false, "XG workloads require NeiroKit 0.9.0 or later");
#endif
        };
        // A SoundFont zone can specify a send even with CC91 or CC93
        // at zero. Switch off that return to isolate each dry reference.
        if (part.room == 0) parameter({2, 1, 0, 0, 0});
        if (part.chorus == 0) parameter({2, 1, 0x20, 0, 0});
        if (part.chain) {
            // Set up compressor, drive, Variation auto-pan and both
            // system returns outside the timing window. Measure playing
            // through the chain, including the timestamped controllers.
            parameter({3, 0, 0, 0x53, 0});
            parameter({3, 0, 12, 0});
            parameter({3, 1, 0, 0x4a, 0});
            parameter({3, 1, 12, 0});
            parameter({2, 1, 0x40, 0x47, 0});
            parameter({2, 1, 0x5b, 0});
            parameter({2, 1, 0x2e, 48});
        }
        neiro_live_render_planar(live, l.data(), r.data(), frames, 0);
    };
    // The first pass samples elapsed time, with PCM validation outside
    // the timed section. It also warms up the complete timeline.
    reset();
    for (size_t i = 0, index = 0; i < count; ++i) {
        auto start = mach_absolute_time();
        render(line.blocks[i], index);
        wall[i] = (mach_absolute_time() - start) * line.nsPerTick * 0.001;
        for (unsigned j = 0; j < frames; ++j) {
            for (float x : {l[j], r[j]}) {
                check(std::isfinite(x), "Non-finite sample");
                if (onset < 0 && std::abs(x) >= 1e-6f) onset = long(i * frames + j);
                uint32_t bits;
                std::memcpy(&bits, &x, sizeof bits);
                hash = (hash ^ bits) * 1099511628211ull;
            }
        }
    }
    check((part.keys != 0) == (onset >= 0), "Unexpected onset. Use a melodic bank 0, program 0.");
    // One pair of thread-clock reads for the entire second pass. Exclude
    // logging, validation, tick conversion and time spent off the CPU.
    reset();
    size_t index = 0;
    const auto start = threadNanoseconds();
    for (const auto &block : line.blocks) render(block, index);
    const auto stop = threadNanoseconds();
    check(stop >= start && stop != 0, "Invalid thread CPU time");
    const auto elapsed = stop - start;
    check(!neiro_live_overruns(live) && index == line.messages.size(), "Incomplete MIDI timeline");
    const double cpu = elapsed * 0.001 / count;
    std::sort(wall.begin(), wall.end());
    auto percentile = [&](double p) { return wall[size_t(std::ceil(p * count)) - 1]; };
    const auto late = wall.end() - std::upper_bound(wall.begin(), wall.end(), budget);
    std::printf("%u,%u,%s,%zu,%zu,%ld,%.4f,%.4f,%.4f,%.4f,%.4f,%td,%016llx\n",
                rate, frames, part.name, count, index, onset, cpu, 100 * cpu / budget,
                percentile(.5), percentile(.99), wall.back(), late, (unsigned long long)hash);
    std::fflush(stdout);
}
} // namespace

int main(int argc, char **argv) {
    const bool xg = argc == 5 && !std::strcmp(argv[4], "--xg");
    if (argc != 4 && !xg) return 2;
    unsigned frames = std::atoi(argv[2]), seconds = std::atoi(argv[3]);
    if (!frames || frames > 4096 || !seconds || seconds > 60) return 2;
    NeiroErrorInfo info{};
    NeiroPresetAddress piano{};
    auto *source = neiro_bank_open_ex(argv[1], NEIRO_BANK_MAPPED, &info);
    check(source, info.message);
    auto *prepared = neiro_bank_prepare(source, &piano, 1, 256u << 20, &info);
    neiro_bank_free(source);
    check(prepared, info.message);
    std::puts("rate,frames,case,blocks,events,onset_frame,cpu_us,core_pct,p50_us,p99_us,max_us,late,pcm_hash");
    for (unsigned rate : {48000, 96000}) {
        auto *synth = neiro_synth_create_ex(prepared, rate, 64, &info);
        check(synth, info.message);
        if (xg) check(neiro_synth_configure(synth, NEIRO_XG, 0, nullptr, 0), "XG setup unavailable");
        auto *live = neiro_live_create_ex(synth, xg ? nullptr : &piano, NEIRO_LIVE_TRIM_DEFAULT_DELAY, &info);
        check(live, info.message);
        constexpr Part cases[] = {{"idle", 0}, {"single", 1}, {"pedal", 8}, {"expression", 8, true},
                                  {"effects", 8, true, true}, {"chord", 64}};
        constexpr Part xgCases[] = {
            {"xg-idle", 0}, {"xg-dry", 1, false, false, 0, 0}, {"xg-single", 1},
            {"xg-single-chorus", 1, false, false, 0, 40},
            {"xg-single-both", 1, false, true}, {"xg-single-chain", 1, false, true, -1, -1, true},
            // The default XG pressure depth is now zero. Isolate it
            // from the cross-version dry pedal and wheel comparison.
            {"xg-pedal", 8, true, false, 0, 0, false, false},
            {"xg-pressure", 8, true, false, 0, 0}, {"xg-room", 8, true, false, 64, 0},
            {"xg-chorus", 8, true, false, 0, 40}, {"xg-both", 8, true, true},
            {"xg-chain", 8, true, true, -1, -1, true}, {"xg-chord", 64, false, true}
        };
        if (xg) {
            for (auto part : xgCases) measure(live, part, rate, frames, seconds);
        } else {
            for (auto part : cases) measure(live, part, rate, frames, seconds);
        }
        neiro_live_free(live);
    }
    neiro_bank_free(prepared);
}
