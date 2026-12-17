// SPDX-License-Identifier: MIT
#include "ResamplerSpan.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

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

namespace {
// Keep the single rounding of the original scalar boundary sum, even
// if the compiler vectorizes the loads and separate accumulators.
inline float edgeAdd(float sum, float weight, float sample) {
#if defined(__ARM_FEATURE_FMA)
    return std::fma(weight, sample, sum);
#else
    return sum + weight * sample;
#endif
}

inline float dot32(const float *samples, const float *kernel) {
    return simd_reduce_add(detail::products32(samples, kernel));
}
} // namespace

bool Resampler::span(const Bank &bank, const Region &r, double &position, double step,
                     bool loop, bool wrapped, float *output, size_t count) const {
    return span(bank, r, position, step, loop, wrapped, output, count, [](float x) { return x; });
}

bool Resampler::boundarySpan(const Bank &bank, const Region &r, double &position, double step,
                             bool loop, bool wrapped, float *output, size_t count) const {
    const auto begin = wrapped ? r.loopBegin : r.begin;
    const auto end = loop ? r.loopEnd : r.end;
    // Near an attack or wrap, build a padded source interval once.
    // Each playhead must stay within this pass through the sample.
    if (count > 16 || position < begin || position + (count - 1) * step >= end) return false;
    int64_t start = int64_t(position) - (taps / 2 - 1);
    alignas(16) float scratch[maxPoints];
    const float *input[16], *weights[16];
    bool edge[16];
    int64_t limit = start;
    double p = position;
    for (size_t i = 0; i < count; ++i) {
        const int64_t c = int64_t(p), a = c - (taps / 2 - 1);
        limit = a + taps;
        if (c >= end || limit - start > int64_t(maxPoints)) return false;
        edge[i] = a < begin || limit > end;
        input[i] = scratch + (a - start);
        weights[i] = (*band)[int((p - c) * phases + 0.5)].data();
        p += step;
    }
    for (int64_t i = start; i < limit; ++i) {
        int64_t j = i;
        if (i < begin) {
            if (!wrapped) { scratch[i - start] = 0; continue; }
            j = int64_t(r.loopEnd) - 1 - (int64_t(r.loopBegin) - 1 - i) % (r.loopEnd - r.loopBegin);
        } else if (i >= end) {
            if (!loop) { scratch[i - start] = 0; continue; }
            j = r.loopBegin + (i - end) % (r.loopEnd - r.loopBegin);
        }
        scratch[i - start] = bank.sample(r, j);
    }
    for (size_t i = 0; i < count; ) {
        if (!edge[i]) {
            output[i] = dot32(input[i], weights[i]);
            ++i;
        } else if (i + 4 <= count && edge[i + 1] && edge[i + 2] && edge[i + 3]) {
            // Four independent sums overlap while keeping tap order.
            float sums[4]{};
            for (int k = 0; k < taps; ++k) {
                for (int j = 0; j < 4; ++j)
                    sums[j] = edgeAdd(sums[j], weights[i + j][k], input[i + j][k]);
            }
            std::copy_n(sums, 4, output + i);
            i += 4;
        } else {
            float sum = 0;
            for (int k = 0; k < taps; ++k) sum = edgeAdd(sum, weights[i][k], input[i][k]);
            output[i++] = sum;
        }
    }
    position = p;
    return true;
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
        if (r.pcm) return dot32(r.pcm + (first - r.begin), weights.data());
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
        result = edgeAdd(result, weight, value);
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
