// SPDX-License-Identifier: MIT
#pragma once
#import "NeiroAudio.h"
#include "NeiroCore.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <simd/simd.h>

namespace neiro::audio {

// Optional final gain stage. One gain for the stereo pair with instantaneous
// attack and 80 ms recovery, with no lookahead or block of extra latency.
struct Limiter {
    double gain, recovery;

    void process(float *left, float *right, UInt32 frames) {
        UInt32 i = 0;
        // With unity gain, a quiet block is already the exact output.
        // Ordered comparisons also send NaN/Inf to the scalar path. Stop
        // skipping at the first peak, including during the entire release.
        if (gain == 1) {
            for (; frames - i >= 16; i += 16) {
                simd_int4 safe = -1;
                for (unsigned k = 0; k < 16; k += 4) {
                    simd_float4 l, r;
                    std::memcpy(&l, left + i + k, sizeof l);
                    std::memcpy(&r, right + i + k, sizeof r);
                    safe &= (simd_abs(l) < 0.999f) & (simd_abs(r) < 0.999f);
                }
                if (!simd_all(safe)) break;
            }
        }
        for (; i < frames; ++i) {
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

inline OSStatus render(NeiroLive *live, Limiter *limiter, BOOL *silence, const AudioTimeStamp *stamp,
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

template<class Block>
inline AVAudioSourceNode *sourceNode(AVAudioFormat *format, Block block) NS_RETURNS_RETAINED {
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
    return node;
}

} // namespace neiro::audio
