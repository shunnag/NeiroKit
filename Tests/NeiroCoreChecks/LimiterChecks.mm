// SPDX-License-Identifier: MIT
#include "Render.h"
#include <algorithm>
#include <array>
#include <cstring>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <limits>

template <size_t N>
static void check(std::array<float, N> &l, std::array<float, N> &r, unsigned size, double &gain, double step) {
    assert(size + 2 <= N);
    double actual = gain;
    auto x = l, y = r;
    // Deliberately misalign the vector loads and leave guards.
    actual = nk_limit_planar(l.data() + 1, r.data() + 1, size, actual, step);
    for (unsigned i = 1; i <= size; ++i) {
        if (!std::isfinite(x[i]) || !std::isfinite(y[i])) {
            x[i] = y[i] = 0;
            continue;
        }
        double p = std::max(std::abs(x[i]), std::abs(y[i]));
        gain += (1 - gain) * step;
        if (p * gain > 0.999) gain = 0.999 / p;
        x[i] *= float(gain);
        y[i] *= float(gain);
    }
    assert(!std::memcmp(l.data(), x.data(), sizeof l));
    assert(!std::memcmp(r.data(), y.data(), sizeof r));
    assert(actual == gain);
}

int main() {
    // Verify the Swift implementation against an independent scalar reference.
    constexpr float threshold = 0.999f;
    const float peaks[] = {
        -0.f, 0.5f, std::nextafter(threshold, 0.f), threshold, -threshold,
        std::nextafter(threshold, 1.f), -2.f, 20.f,
        std::numeric_limits<float>::quiet_NaN(), INFINITY, -INFINITY
    };
    const double step = 1 - std::exp(-1. / (0.080 * 96000));
    size_t checked = 0;
    for (unsigned size : {1, 4, 15, 16, 17, 31, 32, 47, 64, 127, 128, 255}) {
        for (unsigned k = 0; k < size; ++k) {
            for (float peak : peaks) {
                double gain = 1;
                for (unsigned pass = 0; pass < 2; ++pass) {
                    std::array<float, 258> l{}, r{};
                    l.fill(0.25f);
                    r.fill(-0.375f);
                    if (!pass) (k % 2 ? r : l)[k + 1] = peak;
                    check(l, r, size, gain, step);
                    checked += size;
                }
            }
        }
    }
    // Exercise a long quiet stretch after a peak. At the fixed point of
    // the Double recurrence, converting gain to Float gives exactly one.
    // New peaks must still attack the very same sample, including a tail
    // shorter than one vector and with either channel leading the change.
    for (int hz : {8000, 44100, 48000, 96000, 384000}) {
        const double recovery = 1 - std::exp(-1. / (0.080 * hz));
        double gain = 1;
        for (int block = 0; block <= 3 * hz / 63 + 1; ++block) {
            std::array<float, 65> l, r;
            l.fill(0.4375f);
            r.fill(-0.5625f);
            if (!block) l[1] = 4;
            if (block == 3 * hz / 63 + 1) {
                assert(gain != 1 && float(gain) == 1);
                assert(gain + (1 - gain) * recovery == gain);
                l[13] = -0.f;
                r[37] = std::numeric_limits<float>::quiet_NaN();
                l[57] = -threshold;
                r[63] = 3;
            }
            check(l, r, 63, gain, recovery);
            checked += 63;
        }
    }
    std::printf("Limiter verified %zu stereo frames including peaks, invalid values and recovery\n", checked);
}
