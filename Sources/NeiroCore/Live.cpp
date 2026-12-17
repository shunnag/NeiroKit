// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include "Diagnostic.hpp"
#include <atomic>
#include <mach/mach_time.h>

namespace {

static_assert(std::atomic<uint64_t>::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);
static_assert(std::atomic<size_t>::is_always_lock_free);
constexpr size_t capacity = 1024;

struct Event {
    uint64_t time, order, generation;
    uint8_t port, status, a, b;

    // These messages only change continuous controls. A pedal, note, patch
    // or parameter operation must observe all preceding updates immediately.
    bool continuous() const {
        switch (status & 0xf0) {
            case 0xa0: case 0xd0: case 0xe0: return true;
            case 0xb0:
                switch (a) {
                    case 1: case 2: case 4: case 7: case 10: case 11: case 67:
                    case 71: case 72: case 73: case 74: case 91: case 93: case 94: return true;
                }
        }
        return false;
    }

    // std::push_heap puts the earliest event at the front. Equal timestamps
    // keep producer order, including a Note Off followed by a new Note On.
    bool operator<(const Event &other) const {
        return time != other.time ? time > other.time : order > other.order;
    }
};

struct Slot {
    std::atomic<bool> ready{false};
    Event event{};
};

} // namespace

struct NeiroLive {
    // Separate the write and read cursors on Apple Silicon cache lines.
    alignas(128) std::atomic<uint64_t> write{0}, occupied{0};
    std::atomic<uint64_t> generation{0}, overruns{0}, references{1};
    alignas(128) uint64_t read = 0;
    std::atomic<size_t> lastFrames{0};
    std::atomic_flag rendering = ATOMIC_FLAG_INIT;
    uint64_t playing = 0;
    size_t count = 0;
    std::unique_ptr<NeiroSynth> synth;
    const neiro::Preset *fixed;
    double framesPerTick;
    int trimFrames;
    std::array<Slot, capacity> inbox{};
    std::array<Event, capacity> pending{};

    NeiroLive(NeiroSynth *s, const neiro::Preset *preset, double scale, unsigned options)
        : synth(s), fixed(preset), framesPerTick(scale),
          trimFrames(options & NEIRO_LIVE_TRIM_DEFAULT_DELAY ? int(std::round(s->rate / 1024)) : 0) {
        reset(0);
    }

    // All layers triggered by a single key must move together. An explicit
    // zero-delay layer or an entirely delayed sound keeps its original timing.
    // As in Voice::tick, the sample and filter stay still during volume delay.
    void trimLeadIn(uint64_t previous) {
        auto &voices = synth->voices;
        int earliest = trimFrames + 1;
        for (size_t i = voices.addedBegin; i < voices.addedEnd; ++i) {
            const auto &v = voices.slots[i];
            if (v.region && v.note > previous) earliest = std::min(earliest, v.volume.remaining);
        }
        if (earliest != trimFrames) return;
        for (size_t i = voices.addedBegin; i < voices.addedEnd; ++i) {
            auto &v = voices.slots[i];
            if (!v.region || v.note <= previous) continue;
            v.volume.move(trimFrames);
            if (v.modulation.remaining >= trimFrames) v.modulation.move(trimFrames);
            else for (int i = 0; i < trimFrames; ++i) v.modulation.next();
            v.age += trimFrames;
        }
    }

    void reset(uint64_t epoch) {
        playing = epoch;
        count = 0;
        synth->reset();
        if (fixed) {
            for (unsigned i = 0; i < synth->channels.size(); ++i)
                neiro_synth_select(synth.get(), i, fixed->bank, fixed->program);
        }
    }

    uint64_t overflow() {
        overruns.fetch_add(1, std::memory_order_relaxed);
        return generation.fetch_add(1, std::memory_order_acq_rel) + 1;
    }

    bool submit(Event e) {
        e.generation = generation.load(std::memory_order_acquire);
        // Reserve capacity before taking a ticket. There is no CAS retry
        // budget to exhaust under contention, and refusal leaves no holes.
        // The ticket RMW also orders producers that acquired their capacity
        // in a different order, including writers on the next trip around.
        if (occupied.fetch_add(1, std::memory_order_acquire) >= capacity) {
            occupied.fetch_sub(1, std::memory_order_release);
            overflow();
            return false;
        }
        e.order = write.fetch_add(1, std::memory_order_acq_rel);
        auto &slot = inbox[e.order % capacity];
        slot.event = e;
        slot.ready.store(true, std::memory_order_release);
        return true;
    }

    void collect(uint64_t start) {
        // Snapshot the input once. Continuous incoming traffic cannot extend
        // this quantum, and a future timestamp cannot obstruct a live note.
        const auto end = write.load(std::memory_order_acquire);
        const auto epoch = generation.load(std::memory_order_acquire);
        if (playing != epoch) reset(epoch);
        const auto first = read;
        while (read != end) {
            auto &slot = inbox[read % capacity];
            if (!slot.ready.load(std::memory_order_acquire)) break;
            auto event = slot.event;
            slot.ready.store(false, std::memory_order_relaxed);
            ++read;
            if (event.generation != playing) continue;
            if (count == pending.size()) {
                reset(overflow());
                continue;
            }
            // All newly arrived late and immediate events land at frame 0.
            // Preserve submission order across the two timestamp conventions
            // so a late Note Off cannot jump ahead of an immediate Note On.
            if (event.time < start || !start) event.time = start;
            pending[count++] = event;
            std::push_heap(pending.begin(), pending.begin() + count);
        }
        if (read != first) occupied.fetch_sub(read - first, std::memory_order_release);
    }

    template<size_t stride>
    void render(float *left, float *right, size_t frames, uint64_t start) {
        // A second graph is a host error. Even if two callbacks overlap,
        // neither can race the other's voice state or block the device.
        if (rendering.test_and_set(std::memory_order_acquire)) {
            for (size_t i = 0; i < frames; ++i) left[i * stride] = right[i * stride] = 0;
            return;
        }
        collect(start);
        size_t cursor = 0;
        neiro::ControlChanges changes;
        // Apply all MIDI semantics in order. Recalculate voice generators
        // only once per part for consecutive controls at the same frame.
        auto flush = [&] {
            while (changes.pending) {
                const unsigned part = __builtin_ctz(changes.pending);
                synth->update(part, nullptr, changes.fields[part]);
                changes.fields[part] = 0;
                changes.pending &= changes.pending - 1;
            }
        };
        auto renderUntil = [&](size_t frame) {
            if (frame <= cursor) return;
            flush();
            synth->render<stride, false>(left + stride * cursor, right + stride * cursor, frame - cursor);
            cursor = frame;
        };
        while (count) {
            const Event next = pending[0];
            if (start && next.time > start) {
                const double offset = (next.time - start) * framesPerTick + 0.5;
                if (offset >= frames) break;
                renderUntil(size_t(offset));
            }
            std::pop_heap(pending.begin(), pending.begin() + count);
            --count;
            if (fixed && (next.status & 0xf0) == 0xc0) continue;
            const bool batch = next.continuous();
            if (!batch) flush();
            const auto previous = synth->noteSerial;
            if (trimFrames && (next.status & 0xf0) == 0x90) synth->voices.trackAdditions();
            synth->message(next.port, next.status, next.a, next.b, batch ? &changes : nullptr);
            if (trimFrames && synth->noteSerial != previous) trimLeadIn(previous);
        }
        renderUntil(frames);
        lastFrames.store(frames, std::memory_order_relaxed);
        rendering.clear(std::memory_order_release);
    }
};

NeiroLive *neiro_live_create(NeiroSynth *synth, const NeiroPresetAddress *address, NeiroErrorInfo *info) {
    return neiro_live_create_ex(synth, address, 0, info);
}

NeiroLive *neiro_live_create_ex(NeiroSynth *synth, const NeiroPresetAddress *address,
                                unsigned options, NeiroErrorInfo *info) {
    return neiro::attempt<NeiroLive *>(info, nullptr, [&] {
        if (options & ~unsigned(NEIRO_LIVE_TRIM_DEFAULT_DELAY))
            throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Unknown live playback option"};
        if (!synth || synth->bank->decoded.empty())
            throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Live playback requires prepared presets"};
        const neiro::Preset *fixed = nullptr;
        if (address) {
            if (synth->preferred != NEIRO_AUTO)
                throw neiro::Failure{NEIRO_ERROR_PROFILE, "A fixed preset requires the automatic profile"};
            fixed = synth->bank->find(address->bank, address->program);
            if (!fixed) throw neiro::Failure{NEIRO_ERROR_MISSING_PRESET, "Preset not prepared"};
        }
        mach_timebase_info_data_t base{};
        if (mach_timebase_info(&base) != KERN_SUCCESS || !base.denom)
            throw neiro::Failure{NEIRO_ERROR_INTERNAL, "Host clock unavailable"};
        return new NeiroLive(synth, fixed, synth->rate * base.numer / (1e9 * base.denom), options);
    });
}

NeiroLive *neiro_live_retain(NeiroLive *live) NEIRO_REALTIME {
    if (live) live->references.fetch_add(1, std::memory_order_relaxed);
    return live;
}

void neiro_live_free(NeiroLive *live) {
    if (live && live->references.fetch_sub(1, std::memory_order_acq_rel) == 1) delete live;
}

int neiro_live_send(NeiroLive *live, unsigned port, uint8_t status, uint8_t a, uint8_t b,
                    uint64_t time) NEIRO_REALTIME {
    if (!live || port > 1 || status < 0x80 || status >= 0xf0 || a > 127 || b > 127) return 0;
    return live->submit({time, 0, 0, uint8_t(port), status, a, b});
}

void neiro_live_panic(NeiroLive *live) NEIRO_REALTIME {
    if (live) live->generation.fetch_add(1, std::memory_order_acq_rel);
}

uint64_t neiro_live_overruns(const NeiroLive *live) NEIRO_REALTIME {
    return live ? live->overruns.load(std::memory_order_relaxed) : 0;
}

size_t neiro_live_last_frames(const NeiroLive *live) NEIRO_REALTIME {
    return live ? live->lastFrames.load(std::memory_order_relaxed) : 0;
}

void neiro_live_render(NeiroLive *live, float *pcm, size_t frames, uint64_t time) NEIRO_REALTIME {
    if (live && pcm && frames) live->render<2>(pcm, pcm + 1, frames, time);
}

void neiro_live_render_planar(NeiroLive *live, float *l, float *r, size_t frames, uint64_t time) NEIRO_REALTIME {
    if (live && l && r && frames) live->render<1>(l, r, frames, time);
}
