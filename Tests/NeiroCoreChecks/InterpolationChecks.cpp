// SPDX-License-Identifier: MIT
// Compare every successful batched read with the original one-frame operation.
#include "ResamplerSpan.hpp"
#include <cassert>
#include <cmath>
#include <cstdio>

int main(int argc, char **argv) {
    assert(argc == 2);
    auto *source = neiro_bank_open(argv[1], nullptr, 0);
    assert(source);
    const auto &bank = *source->data;
    const auto &first = bank.presets.front().regions.front();
    assert(first.end - first.begin >= 128);
    float decoded[128];
    for (size_t i = 0; i < 128; ++i) decoded[i] = bank.sample(first, first.begin + i);
    neiro::Resampler filter;
    filter.prepare();
    size_t verified = 0, scalar = 0;
    for (int storage : {0, 1, 2}) {
        neiro::Region r;
        r.begin = storage == 2 ? 0x7fff0000u : first.begin;
        r.end = r.begin + 128;
        r.pcm = storage ? decoded : nullptr;
        // Straddle every phase rounding boundary for the interior vector
        // path, including rounding up to kernel 512 rather than shifting
        // the source window. Thirteen frames exercise the scalar remainder.
        for (int half = 1; half < 1024; half += 2) {
            const double at = (r.begin + 32.) + half / 1024.;
            for (double position : {std::nextafter(at, 0.), at, std::nextafter(at, at + 1)}) {
                for (double stride : {0.5, 1.0, 1.71875}) {
                    filter.setStride(stride);
                    double cursor = position, p = position;
                    float block[13];
                    assert(filter.span(bank, r, cursor, stride, false, false, block, 13));
                    for (float frame : block) {
                        assert(frame == filter.sample(bank, r, p, false, false));
                        p += stride;
                        ++verified;
                    }
                    assert(cursor == p);
                }
            }
        }
        for (unsigned start : {0, 1, 15, 16, 36}) {
            for (unsigned length : {1, 2, 3, 8, 13, 15, 16, 17, 31, 32, 33, 47, 65, 92}) {
                r.loopBegin = r.begin + start;
                r.loopEnd = r.loopBegin + length;
                for (bool wrapped : {false, true}) for (bool loop : {false, true}) {
                    auto begin = wrapped ? r.loopBegin : r.begin;
                    auto end = loop ? r.loopEnd : r.end;
                    for (double stride : {0.001, 0.089, 0.31, 0.5, 0.999, 1.0, 1.3, 3.87, 7.1}) {
                        filter.setStride(stride);
                        for (double position : {double(begin), begin + .9999, begin + 14.9,
                                                end - 29.1, end - 15.25, end - .04}) {
                            if (position < begin || position >= end) continue;
                            for (size_t count : {4, 5, 8, 15, 16, 17, 32, 63, 64}) {
                                float block[64];
                                double cursor = position;
                                size_t processed = 0;
                                auto apply = [&](float x) { return x * float(++processed); };
                                if (!filter.span(bank, r, cursor, stride, loop, wrapped, block, count, apply)) {
                                    assert(cursor == position && processed == 0);
                                    ++scalar;
                                    continue;
                                }
                                double p = position;
                                for (size_t i = 0; i < count; ++i) {
                                    assert(p < end);
                                    const float one = filter.sample(bank, r, p, loop, wrapped);
                                    assert(std::isfinite(one) && one * float(i + 1) == block[i]);
                                    p += stride;
                                    ++verified;
                                }
                                assert(cursor == p && processed == count);
                            }
                        }
                    }
                }
            }
        }
    }
    assert(verified && scalar);
    std::printf("Verified %zu samples and %zu cursor-preserving fallbacks\n", verified, scalar);
    neiro_bank_free(source);
}
