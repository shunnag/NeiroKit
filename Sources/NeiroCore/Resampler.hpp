// SPDX-License-Identifier: MIT
#pragma once
#include "Bank.hpp"
#include <algorithm>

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

    static constexpr size_t maxPoints = 96;
    bool boundarySpan(const Bank &bank, const Region &region, double &position, double step,
                      bool loop, bool wrapped, float *output, size_t count) const;

    const Table *kernels = nullptr;
    const Band *band = nullptr;

public:
    void prepare();
    void setStride(double step) {
        int index = step <= 1 ? bands - 1 : std::max(1, int(bands / step)) - 1;
        band = &kernels->data[index];
    }
    // Up to one mix block. A playhead that crosses an end point
    // needs the scalar path. Failure leaves the cursor unchanged.
    bool span(const Bank &bank, const Region &region, double &position, double step,
              bool loop, bool wrapped, float *output, size_t count) const;
    // See ResamplerSpan.hpp. A failed read never calls the processor.
    template<class Process>
    bool span(const Bank &bank, const Region &region, double &position, double step,
              bool loop, bool wrapped, float *output, size_t count, Process process) const;
    float sample(const Bank &bank, const Region &region, double position,
                 bool loop, bool wrapped) const;
};

} // namespace neiro
