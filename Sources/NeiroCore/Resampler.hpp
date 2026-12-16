// SPDX-License-Identifier: MIT
#pragma once
#include "Bank.hpp"

namespace neiro {

/// A windowed-sinc interpolator. All voices share the read-only kernel bank.
/// Selecting a narrower passband when stepping faster than the source prevents
/// high partials from folding back into the output band on upward transposition.
class Resampler {
    static constexpr int taps = 32, phases = 512, bands = 32;
    using Kernel = std::array<float, taps>;
    using Band = std::array<Kernel, phases + 1>;

    struct Table {
        std::array<Band, bands> data;
        Table();
    };

    static const Table &table();
    const Band *band = nullptr;

public:
    static void prepare() { (void)table(); }
    void setStride(double step);
    float sample(const Bank &bank, const Region &region, double position,
                 bool loop, bool wrapped) const;
};

} // namespace neiro
