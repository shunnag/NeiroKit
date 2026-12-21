// SPDX-License-Identifier: MIT
// macOS only. Send private virtual notes through Core MIDI and time actual
// AVAudioEngine render requests. Every buffer is zeroed before it leaves this
// source node. No microphone, recording or external MIDI. No hardware changes
// unless --built-in --quantum <64|128> are both requested.
#include "../Sources/NeiroAudio/Render.h"
#include "OutputDevice.hpp"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <CoreAudio/HostTime.h>
#include <unistd.h>
#include <vector>

namespace {
void check(bool ok, const char *message) {
    if (ok) return;
    std::fprintf(stderr, "%s\n", message);
    std::exit(1);
}

struct Probe {
    NeiroLive *live{};
    NKLimiter limiter{};
    double ticksPerFrame{};
    std::atomic<uint64_t> received{0};
    std::atomic<bool> armed{false};
    std::atomic<unsigned> quiet{0};
    std::atomic<unsigned> blocks{0}, overruns{0};
    uint64_t ready{}, output{}, entered{};
    unsigned offset{}, quantum{};

    OSStatus render(BOOL *silence, const AudioTimeStamp *stamp, UInt32 frames, AudioBufferList *out) {
        auto begin = AudioGetCurrentHostTime();
        OSStatus result = NKRender(live, &limiter, silence, stamp, frames, out);
        auto end = AudioGetCurrentHostTime();
        if (result) return result;
        blocks.fetch_add(1, std::memory_order_relaxed);
        if (end - begin > frames * ticksPerFrame) overruns.fetch_add(1, std::memory_order_relaxed);
        auto *buffers = out->mBuffers;
        auto *l = static_cast<float *>(buffers[0].mData);
        auto *r = static_cast<float *>(buffers[1].mData);
        auto time = (stamp->mFlags & kAudioTimeStampHostTimeValid) ? stamp->mHostTime : 0;
        unsigned i = 0;
        while (i < frames && std::max(std::abs(l[i]), std::abs(r[i])) < 1e-6f) ++i;
        std::fill_n(l, frames, 0);
        std::fill_n(r, frames, 0);
        *silence = YES;
        if (i == frames) {
            quiet.fetch_add(1, std::memory_order_release);
        } else if (armed.load(std::memory_order_acquire)) {
            entered = begin;
            ready = end;
            output = time;
            offset = i;
            quantum = frames;
            armed.store(false, std::memory_order_release);
        }
        return noErr;
    }
};

void summary(const char *title, std::vector<double> &a) {
    std::sort(a.begin(), a.end());
    auto p = [&](double fraction) { return a[size_t(std::ceil(fraction * a.size())) - 1]; };
    std::printf("%-36s %8.4f %8.4f %8.4f %8.4f\n", title, p(.50), p(.95), p(.99), a.back());
}

template<typename Test>
void waitFor(Test test, const char *failure) {
    for (int i = 0; i < 5000; ++i) {
        check(!output::interrupted, "Interrupted");
        if (test()) return;
        usleep(200);
    }
    check(false, failure);
}
enum class ProbeRoute { midi1, midi2, system };
int measure(const char *path, int count, bool trim, UInt32 quantum, ProbeRoute mode) {
    @autoreleasepool {
        AVAudioEngine *engine = [[AVAudioEngine alloc] init];
        if (output::device) {
            check(output::device == output::builtIn(), "Built-in output changed");
            AUAudioUnit *unit = engine.outputNode.AUAudioUnit;
            if (unit.deviceID != output::device)
                check([unit setDeviceID:output::device error:nil], "Cannot open the built-in output");
            check(unit.deviceID == output::device, "Could not bind the built-in output");
        }
        const double rate = [engine.outputNode outputFormatForBus:0].sampleRate;
        check(rate > 0, "No active audio output");
        NeiroErrorInfo info{};
        auto *bank = neiro_bank_open_ex(path, NEIRO_BANK_MAPPED, &info);
        check(bank, info.message);
        NeiroPresetAddress preset{};
        auto *prepared = neiro_bank_prepare(bank, &preset, 1, 256U << 20, &info);
        neiro_bank_free(bank);
        check(prepared, info.message);
        auto *s = neiro_synth_create_ex(prepared, rate, 64, &info);
        neiro_bank_free(prepared);
        check(s, info.message);
        Probe probe;
        Probe *p = &probe;
        p->live = neiro_live_create_ex(s, &preset, trim ? NEIRO_LIVE_TRIM_DEFAULT_DELAY : 0, &info);
        check(p->live, info.message);
        p->limiter = {1, 1 - std::exp(-1 / (0.080 * rate))};
        const double ms = 1000. / AudioGetHostClockFrequency();
        p->ticksPerFrame = 1000. / (rate * ms);

        const auto sourceProtocol = mode == ProbeRoute::midi1 ? kMIDIProtocol_1_0 : kMIDIProtocol_2_0;
        const auto inputProtocol = mode == ProbeRoute::midi2 ? kMIDIProtocol_2_0 : kMIDIProtocol_1_0;
        // Retain the only client until process exit. Disposing it between
        // measurements can shut down the server and prevent reconnection.
        static const MIDIClientRef client = [] {
            MIDIClientRef ref{};
            check(!MIDIClientCreateWithBlock(CFSTR("NeiroKit benchmark"), &ref, nil), "Core MIDI unavailable");
            return ref;
        }();
        MIDIEndpointRef source;
        MIDIPortRef input;
        check(!MIDISourceCreateWithProtocol(client, CFSTR("Local timing"), sourceProtocol, &source),
              "Failed to create virtual source");
        // An optimized loop can cache this key before Core MIDI initializes it.
        // Read it after source creation and verify privacy before connecting.
        CFStringRef const volatile *keyAddress = &kMIDIPropertyPrivate;
        const auto privateKey = *keyAddress;
        SInt32 hidden = 0;
        check(privateKey && !MIDIObjectSetIntegerProperty(source, privateKey, 1) &&
              !MIDIObjectGetIntegerProperty(source, privateKey, &hidden) && hidden == 1,
              "Cannot verify private MIDI source");
        check(!MIDIInputPortCreateWithProtocol(client, CFSTR("Timing"), inputProtocol, &input,
            ^(const MIDIEventList *events, void *) noexcept NEIRO_REALTIME {
                p->received.store(AudioGetCurrentHostTime(), std::memory_order_release);
                if (mode == ProbeRoute::midi2)
                    neiro_midi_receive_translating(p->live, 0, -1, events);
                else
                    neiro_midi_receive(p->live, 0, -1, events);
            }), "Cannot open input port");
        check(!MIDIPortConnectSource(input, source, nullptr), "Cannot connect private source");

        AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:2];
        if (quantum && !output::requested)
            check(output::configure(quantum), "Unsupported hardware quantum");
        auto block = ^OSStatus(BOOL *silent, const AudioTimeStamp *stamp, UInt32 frames,
                               AudioBufferList *out) noexcept NEIRO_REALTIME {
            return p->render(silent, stamp, frames, out);
        };
        AVAudioSourceNode *node = NKSourceNode(fmt, block);
        [engine attachNode:node];
        [engine connect:node to:engine.mainMixerNode format:fmt];
        [engine prepare];
        NSError *error = nil;
        check([engine startAndReturnError:&error], "Could not start AVAudioEngine");
        if (output::device)
            check(engine.outputNode.AUAudioUnit.deviceID == output::device, "Built-in device not active");
        std::vector<double> transport, dsp, rendered, presented;
        unsigned late = 0, shortest = UINT32_MAX, longest = 0;
        for (int i = 0; i < count; ++i) {
            neiro_live_panic(p->live);
            auto before = p->quiet.load(std::memory_order_acquire);
            waitFor([&] { return p->quiet.load(std::memory_order_acquire) >= before + 2; },
                    "No silent output after reset");
            // Vary the phase relative to the I/O callback, deterministically.
            usleep(unsigned(i * 7919) % 11003);
            MIDIEventList events{};
            MIDIEventPacket *packet = MIDIEventListInit(&events, sourceProtocol);
            const MIDIMessage_64 note = MIDI2NoteOn(0, 0, 69, 0, 0, 115 << 9);
            const bool two = mode != ProbeRoute::midi1;
            const UInt32 words[] = {two ? note.word0 : MIDI1UPNoteOn(0, 0, 69, 115), note.word1};
            p->armed.store(true, std::memory_order_release);
            uint64_t sent = AudioGetCurrentHostTime();
            check(MIDIEventListAdd(&events, sizeof events, packet, sent, two ? 2 : 1, words), "Could not build packet");
            check(!MIDIReceivedEventList(source, &events), "MIDI send failed");
            waitFor([&] { return !p->armed.load(std::memory_order_acquire); },
                    "No onset detected for note 69 on bank 0, program 0");
            uint64_t received = p->received.load(std::memory_order_acquire);
            check(received >= sent && p->ready >= received && p->output, "Invalid device timestamp");
            transport.push_back(double(received - sent) * ms);
            rendered.push_back(double(p->ready - received) * ms);
            dsp.push_back(double(p->ready - p->entered) * ms);
            presented.push_back((double(p->output) - double(sent)) * ms + p->offset * 1000. / rate);
            shortest = std::min(shortest, p->quantum);
            longest = std::max(longest, p->quantum);
            if ((p->ready - p->entered) * ms > 1000. * p->quantum / rate) ++late;
        }
        [engine stop];
        MIDIPortDisconnectSource(input, source);
        MIDIPortDispose(input);
        MIDIEndpointDispose(source);
        auto overflow = neiro_live_overruns(p->live);
        neiro_live_free(p->live);
        std::printf("SF2 default delay %s, render cost exceeded budget on %u/%u blocks\n",
                    trim ? "trimmed when eligible" : "preserved", p->overruns.load(), p->blocks.load());
        std::printf("%d notes, %.0f Hz, quantum %u-%u frames, onset block overruns %u, input overruns %llu\n",
                    count, rate, shortest, longest, late, (unsigned long long)overflow);
        std::puts("milliseconds                              p50      p95      p99      max");
        summary("source to MIDI receiver", transport);
        summary("render cost of first audible block", dsp);
        summary("MIDI receiver to PCM ready", rendered);
        summary("source to onset host timestamp", presented);
        if (quantum && (shortest != quantum || longest != quantum)) {
            std::fprintf(stderr, "The observed render size differs from the requested size.\n");
            return 1;
        }
        return late || overflow || p->overruns.load() ? 1 : 0;
    }
}
} // namespace

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    int count = 500;
    bool trim = false, both = false, builtIn = false;
    UInt32 quantum = 0;
    ProbeRoute mode = ProbeRoute::midi1;
    for (int i = 2; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--trim")) trim = true;
        else if (!std::strcmp(argv[i], "--compare-trim")) both = true;
        else if (!std::strcmp(argv[i], "--built-in")) builtIn = true;
        else if (!std::strcmp(argv[i], "--midi2") || !std::strcmp(argv[i], "--system-midi2")) {
            if (mode != ProbeRoute::midi1) return 2;
            mode = !std::strcmp(argv[i], "--midi2") ? ProbeRoute::midi2 : ProbeRoute::system;
        }
        else if (!std::strcmp(argv[i], "--notes") && i + 1 < argc) count = std::atoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--quantum") && i + 1 < argc) {
            ++i;
            if (!std::strcmp(argv[i], "64")) quantum = 64;
            else if (!std::strcmp(argv[i], "128")) quantum = 128;
            else return 2;
        } else return 2;
    }
    if (quantum && !builtIn) return 2;
    if (count <= 0 || count > 10000) return 2;
    if (trim && both) return 2;
    if (builtIn) {
        output::device = output::builtIn();
        check(output::device, "Expected one built-in output");
    }
    if (mode != ProbeRoute::midi1)
        std::puts(mode == ProbeRoute::midi2 ? "MIDI 2.0 source, NeiroKit translation" :
                                           "MIDI 2.0 source, Core MIDI translation");
    int result = measure(argv[1], count, trim, quantum, mode);
    if (both && !output::interrupted) result |= measure(argv[1], count, true, quantum, mode);
    return output::restore() ? result : 1;
}
