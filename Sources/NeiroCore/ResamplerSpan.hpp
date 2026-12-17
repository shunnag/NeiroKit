// SPDX-License-Identifier: MIT
#pragma once
#include "Resampler.hpp"
#include <algorithm>
#include <cstring>
#include <simd/simd.h>

namespace neiro {
namespace detail {
inline simd_float4 products32(const float *samples, const float *kernel) {
    simd_float4 sum = 0;
    for (int k = 0; k < 32; k += 4) {
        simd_float4 pcm, coeff;
        std::memcpy(&pcm, samples + k, sizeof pcm);
        std::memcpy(&coeff, kernel + k, sizeof coeff);
        sum += coeff * pcm;
    }
    return sum;
}

#if defined(__aarch64__)
// On arm64 simd_reduce_add adds low to high, then the two partial sums.
// Do the same four reductions together without changing their rounding.
inline simd_float4 reduceFour(simd_float4 a, simd_float4 b, simd_float4 c, simd_float4 d) {
    auto pair = [](simd_float4 x, simd_float4 y) {
        return __builtin_shufflevector(x, y, 0, 1, 4, 5)
             + __builtin_shufflevector(x, y, 2, 3, 6, 7);
    };
    simd_float4 ab = pair(a, b), cd = pair(c, d);
    return __builtin_shufflevector(ab, cd, 0, 2, 4, 6)
         + __builtin_shufflevector(ab, cd, 1, 3, 5, 7);
}
#endif
} // namespace detail

template<class Process>
bool Resampler::span(const Bank &bank, const Region &r, double &position, double step,
                     bool loop, bool wrapped, float *output, size_t count, Process process) const {
    static_assert(taps == 32);
    const auto begin = wrapped ? r.loopBegin : r.begin;
    const auto end = loop ? r.loopEnd : r.end;
    const double first = position - (taps / 2 - 1);
    if (first < begin || first + (count - 1) * step + taps + 1 > end) {
        if (!boundarySpan(bank, r, position, step, loop, wrapped, output, count)) return false;
        for (size_t i = 0; i < count; ++i) output[i] = process(output[i]);
        return true;
    }
    const size_t initial = size_t(position);
    const size_t start = initial - (taps / 2 - 1);
    const float *samples;
    alignas(16) float scratch[maxPoints];
    if (r.pcm) {
        samples = r.pcm + (start - r.begin);
    } else {
        // The windows overlap heavily. Decode each source point only once,
        // including the low byte of 24-bit SF2, before the vector dot products.
        size_t points = size_t((count - 1) * step) + taps + 2;
        if (points > maxPoints) return false;
        points = std::min(points, end - start);
        for (size_t i = 0; i < points; ++i) scratch[i] = bank.sample(r, start + i);
        samples = scratch;
    }
    const auto &coeff = *band;
    double p = position;
    auto next = [&] {
        // For interior samples p >= 15. Scale by a power of two and
        // truncate once to obtain both the sample index and the rounding
        // bit. Do not carry phase 512 into the next source sample.
        static_assert((phases & (phases - 1)) == 0);
        const uint64_t index = uint64_t(p * (2 * phases));
        const size_t center = index / (2 * phases);
        const size_t phase = (index % (2 * phases) + 1) / 2;
        p += step;
        return detail::products32(samples + (center - initial), coeff[phase].data());
    };
    size_t i = 0;
#if defined(__aarch64__)
    for (; i + 4 <= count; i += 4) {
        // Evaluate in frame order, including each double-precision step.
        simd_float4 a = next(), b = next(), c = next(), d = next();
        simd_float4 sum = detail::reduceFour(a, b, c, d);
        for (size_t k = 0; k < 4; ++k) output[i + k] = process(sum[k]);
    }
#endif
    for (; i < count; ++i) output[i] = process(simd_reduce_add(next()));
    position = p;
    return true;
}

} // namespace neiro
