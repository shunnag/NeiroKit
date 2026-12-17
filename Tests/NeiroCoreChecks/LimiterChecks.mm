// SPDX-License-Identifier: MIT
#include "Render.hpp"
#include <array>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <limits>

int main() {
    // Compare vector skips with one-frame requests through the scalar path.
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
                neiro::audio::Limiter run{1, step}, ref{1, step};
                for (unsigned pass = 0; pass < 2; ++pass) {
                    std::array<float, 258> l{}, r{};
                    l.fill(0.25f);
                    r.fill(-0.375f);
                    if (!pass) (k % 2 ? r : l)[k + 1] = peak;
                    auto x = l, y = r;
                    // Deliberately misalign the vector loads and leave guards.
                    run.process(l.data() + 1, r.data() + 1, size);
                    for (unsigned i = 1; i <= size; ++i) ref.process(&x[i], &y[i], 1);
                    assert(!std::memcmp(l.data(), x.data(), sizeof l));
                    assert(!std::memcmp(r.data(), y.data(), sizeof r));
                    assert(run.gain == ref.gain);
                    checked += size;
                }
            }
        }
    }
    std::printf("Limiter verified %zu stereo frames including peaks, invalid values and recovery\n", checked);
}
