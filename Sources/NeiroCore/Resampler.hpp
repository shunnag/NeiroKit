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

    const Table *kernels = nullptr;
    const Band *band = nullptr;

public:
    void prepare();
    void setStride(double step);
    // One control interval wholly inside a sample or loop. No cursor
    // changes on failure, so boundaries can use the ordinary scalar path.
    bool span(const Bank &bank, const Region &region, double &position, double step,
              bool loop, bool wrapped, float *output, size_t count) const;
    float sample(const Bank &bank, const Region &region, double position,
                 bool loop, bool wrapped) const;
};

} // namespace neiro
