// SPDX-License-Identifier: MIT
#pragma once
#import "NeiroAudio.h"
#include "NeiroCore.h"

#ifdef __cplusplus
#define NK_NOEXCEPT noexcept
extern "C" {
#else
#define NK_NOEXCEPT
#endif
double nk_limit_planar(float *, float *, UInt32, double, double) NEIRO_REALTIME;
UInt32 nk_midi_words(NeiroLive *, unsigned, int, const void *, UInt32, UInt64) NEIRO_REALTIME;
UInt32 nk_midi2_words(NeiroLive *, unsigned, int, const void *, UInt32, UInt64) NEIRO_REALTIME;
#ifdef __cplusplus
}
#endif

typedef struct {
    double gain, recovery;
} NKLimiter;

static inline OSStatus NKRender(NeiroLive *live, NKLimiter *limiter, BOOL *silence,
                                const AudioTimeStamp *stamp, UInt32 frames,
                                AudioBufferList *out) NK_NOEXCEPT NEIRO_REALTIME {
    if (!frames) return noErr;
    if (out->mNumberBuffers != 2) return kAudio_ParamError;
    AudioBuffer *buffers = out->mBuffers;
    for (unsigned i = 0; i < 2; ++i) {
        if (!buffers[i].mData || buffers[i].mNumberChannels != 1 ||
            frames > buffers[i].mDataByteSize / sizeof(float)) return kAudio_ParamError;
    }
    uint64_t time = (stamp->mFlags & kAudioTimeStampHostTimeValid) ? stamp->mHostTime : 0;
    float *left = (float *)buffers[0].mData;
    float *right = (float *)buffers[1].mData;
    neiro_live_render_planar(live, left, right, frames, time);
    if (limiter) limiter->gain = nk_limit_planar(left, right, frames, limiter->gain, limiter->recovery);
    *silence = NO;
    return noErr;
}

#undef NK_NOEXCEPT

typedef OSStatus (^NKRenderBlock)(BOOL *, const AudioTimeStamp *, UInt32, AudioBufferList *) NEIRO_REALTIME;

// The SDK's real-time initializer is explicitly unavailable to Swift.
static inline AVAudioSourceNode *NKSourceNode(AVAudioFormat *format, NKRenderBlock block) NS_RETURNS_RETAINED {
#if (defined(__MAC_27_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_27_0) || \
    (defined(__IPHONE_27_0) && __IPHONE_OS_VERSION_MAX_ALLOWED >= __IPHONE_27_0)
    if (@available(macOS 27.0, iOS 27.0, *)) {
        return [[AVAudioSourceNode alloc] initWithFormat:format realtimeSafeRenderBlock:block];
    }
#endif
    return [[AVAudioSourceNode alloc] initWithFormat:format renderBlock:block];
}
