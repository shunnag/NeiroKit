// SPDX-License-Identifier: MIT
#import "NeiroAudio.h"
#include "NeiroCore.h"
#include <algorithm>
#include <cmath>

namespace {

// The blocks own the instrument independently of Swift and each other.
// Copies/releases happen when installing or destroying a block, never once
// per event or audio buffer. The bodies only access a raw pointer.
struct Owner {
    NeiroLive *value;
    explicit Owner(NeiroLive *p) : value(neiro_live_retain(p)) {}
    Owner(const Owner &o) : Owner(o.value) {}
    ~Owner() { neiro_live_free(value); }
    Owner &operator=(const Owner &) = delete;
};

// Optional final gain stage. One gain for the stereo pair with instantaneous
// attack and 80 ms recovery, with no lookahead or block of extra latency.
struct Limiter {
    double gain, recovery;

    void process(float *left, float *right, UInt32 frames) {
        for (UInt32 i = 0; i < frames; ++i) {
            if (!std::isfinite(left[i]) || !std::isfinite(right[i])) {
                left[i] = right[i] = 0;
                continue;
            }
            double peak = std::max(std::abs(left[i]), std::abs(right[i]));
            gain += (1 - gain) * recovery;
            if (peak * gain > 0.999) gain = 0.999 / peak;
            left[i] *= float(gain);
            right[i] *= float(gain);
        }
    }
};

OSStatus render(NeiroLive *live, Limiter *limiter, BOOL *silence, const AudioTimeStamp *stamp,
                UInt32 frames, AudioBufferList *out) {
    if (!frames) return noErr;
    if (out->mNumberBuffers != 2) return kAudio_ParamError;
    auto *buffers = out->mBuffers;
    for (unsigned i = 0; i < 2; ++i) {
        if (!buffers[i].mData || buffers[i].mNumberChannels != 1 ||
            frames > buffers[i].mDataByteSize / sizeof(float)) return kAudio_ParamError;
    }
    uint64_t time = (stamp->mFlags & kAudioTimeStampHostTimeValid) ? stamp->mHostTime : 0;
    auto *left = static_cast<float *>(buffers[0].mData);
    auto *right = static_cast<float *>(buffers[1].mData);
    neiro_live_render_planar(live, left, right, frames, time);
    if (limiter) limiter->process(left, right, frames);
    *silence = NO;
    return noErr;
}

} // namespace

AVAudioSourceNode *neiro_audio_source(NeiroLive *live, double rate, BOOL limit) {
    Owner owner(live);
    __block Limiter limiter{1, 1 - std::exp(-1 / (0.080 * rate))};
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:2];
    auto block = ^OSStatus(BOOL *silent, const AudioTimeStamp *stamp, AVAudioFrameCount frames,
                           AudioBufferList *out) NEIRO_REALTIME {
        return render(owner.value, limit ? &limiter : nullptr, silent, stamp, frames, out);
    };
    AVAudioSourceNode *node;
#if (defined(__MAC_27_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_27_0) || \
    (defined(__IPHONE_27_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_27_0)
    if (@available(macOS 27.0, iOS 27.0, *)) {
        node = [[AVAudioSourceNode alloc] initWithFormat:format realtimeSafeRenderBlock:block];
    } else
#endif
    {
        node = [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:block];
    }
#if !__has_feature(objc_arc)
    [format release];
#endif
    return node;
}

unsigned neiro_midi_receive(NeiroLive *live, unsigned port, int group, const MIDIEventList *events) {
    if (events->protocol != kMIDIProtocol_1_0 || port > 1 || group < -1 || group > 15) return 0;
    // UMP message widths are determined by the high nibble, including for
    // reserved types. Never treat the continuation words of SysEx as notes.
    constexpr unsigned words[] = {1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4};
    unsigned accepted = 0;
    const auto *packet = events->packet;
    for (UInt32 i = 0; i < events->numPackets; ++i, packet = MIDIEventPacketNext(packet)) {
        const auto *p = packet->words;
        UInt32 remaining = packet->wordCount;
        while (remaining) {
            const UInt32 word = *p;
            unsigned type = word >> 28;
            if (words[type] > remaining) break;
            if (type == kMIDIMessageTypeChannelVoice1 && (group < 0 || int(word >> 24 & 15) == group))
                accepted += neiro_live_send(live, port, uint8_t(word >> 16), uint8_t(word >> 8),
                                             uint8_t(word), packet->timeStamp);
            p += words[type];
            remaining -= words[type];
        }
    }
    return accepted;
}

OSStatus neiro_midi_input(NeiroLive *live, unsigned port, int group, MIDIClientRef client,
                          CFStringRef name, MIDIPortRef *result) {
    Owner owner(live);
    return MIDIInputPortCreateWithProtocol(client, name, kMIDIProtocol_1_0, result,
                                          ^(const MIDIEventList *events, void *) NEIRO_REALTIME {
        neiro_midi_receive(owner.value, port, group, events);
    });
}
