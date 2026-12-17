// SPDX-License-Identifier: MIT
#include "Resampler.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <simd/simd.h>

namespace neiro {

Resampler::Table::Table() {
    constexpr double pi = 3.14159265358979323846;
    constexpr double radius = taps / 2;
    for (int b = 0; b < bands; ++b) {
        double cutoff = double(b + 1) / bands;
        for (int p = 0; p <= phases; ++p) {
            Kernel &kernel = data[b][p];
            double total = 0;
            for (int k = 0; k < taps; ++k) {
                double x = k - (radius - 1) - double(p) / phases;
                double a = pi * x / radius;
                double window = 0.42 + 0.5 * std::cos(a) + 0.08 * std::cos(2 * a);
                double value = x == 0 ? cutoff : std::sin(pi * x * cutoff) / (pi * x);
                kernel[k] = float(value * window);
                total += kernel[k];
            }
            // Keep constants constant across fractional phases and pitch bands.
            for (float &value : kernel) value = float(value / total);
        }
    }
}

void Resampler::prepare() {
    // Only called while creating a synth. Keep the function-local static's
    // initialization guard off the audio callback, even on the first note.
    static const Table shared;
    kernels = &shared;
}

void Resampler::setStride(double step) {
    int index = std::max(1, int(bands / std::max(step, 1.0))) - 1;
    band = &kernels->data[index];
}

float Resampler::sample(const Bank &bank, const Region &r, double position,
                        bool loop, bool wrapped) const {
    int64_t center = int64_t(position);
    int phase = int((position - center) * phases + 0.5);
    const auto &weights = (*band)[phase];
    int64_t first = center - (taps / 2 - 1);
    float result = 0;
    if (first >= (wrapped ? r.loopBegin : r.begin) &&
        first + taps <= (loop ? r.loopEnd : r.end)) {
        // All supported architectures are little endian. Copying four sample
        // points into a vector also supports unaligned RIFF chunk addresses.
        static_assert(taps % 4 == 0);
        simd_float4 sum = 0;
        if (r.pcm) {
            const auto *src = r.pcm + (first - r.begin);
            for (int k = 0; k < taps; k += 4) {
                simd_float4 pcm, coeff;
                std::memcpy(&pcm, src + k, sizeof pcm);
                std::memcpy(&coeff, weights.data() + k, sizeof coeff);
                sum += coeff * pcm;
            }
            return simd_reduce_add(sum);
        }
        for (int k = 0; k < taps; k += 4) {
            simd_short4 hi;
            simd_float4 coeff;
            std::memcpy(&hi, bank.high + 2 * (first + k), sizeof hi);
            std::memcpy(&coeff, weights.data() + k, sizeof coeff);
            simd_float4 pcm = __builtin_convertvector(hi, simd_float4);
            if (bank.low) {
                simd_uchar4 lo;
                std::memcpy(&lo, bank.low + first + k, sizeof lo);
                pcm += __builtin_convertvector(lo, simd_float4) * (1.f / 256.f);
            }
            sum += coeff * pcm;
        }
        return simd_reduce_add(sum) * (1.f / 32768.f);
    }
    // Future taps can wrap on the first pass. Past taps must preserve the
    // original attack until the playhead has actually crossed loopEnd.
    // Split at physical sample boundaries so a loop needs at most one
    // remainder calculation, including when it is shorter than the kernel.
    int64_t index = first;
    int k = 0;
    auto accumulate = [&](float weight, float value) {
#if defined(__ARM_FEATURE_FMA)
        // Keep the original single rounding even when Clang vectorizes
        // the loads and would otherwise round each product separately.
        result = std::fma(weight, value, result);
#else
        result += weight * value;
#endif
    };
    if (wrapped && index < r.loopBegin) {
        const int64_t length = int64_t(r.loopEnd) - r.loopBegin;
        index = int64_t(r.loopEnd) - 1 - (int64_t(r.loopBegin) - 1 - index) % length;
        // For a released mode-3 loop the past can still wrap, while the
        // future must continue into the sample's release section.
        while (first + k < r.loopBegin) {
            accumulate(weights[k++], bank.sample(r, index));
            if (++index == r.loopEnd) index = r.loopBegin;
        }
    } else if (index < r.begin) {
        k = int(r.begin - index);
        index = r.begin;
    }
    const int64_t end = loop ? r.loopEnd : r.end;
    while (k < taps) {
        const int n = int(std::min<int64_t>(taps - k, end - index));
        for (int i = 0; i < n; ++i) accumulate(weights[k + i], bank.sample(r, index + i));
        k += n;
        if (!loop) break;
        index = r.loopBegin;
    }
    return result;
}
} // namespace neiro
