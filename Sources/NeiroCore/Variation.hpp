// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace neiro {

// Rate-independent settings. Keep the original 0.1 ms units even at low
// sample rates where a fractional delay may be shorter than one frame.
struct VariationSettings {
    struct Stereo { float l = 0, r = 0; };
    uint8_t type = 5, part = 127, inputs = 2;
    bool system = false;
    float level = 1, pan = 0, toRoom = 0, toChorus = 0;
    float dry = 1, wet = 1, damping = 1, extra = 1;
    std::array<uint16_t, 4> times{2500, 3750, 3400, 3750};
    Stereo feedback{0.25f, 0.25f};
};

// XG Variation can either receive a shared send (CC94) or replace the dry
// path of one part. Only one connection exists, even with two MIDI ports.
class Variation : private VariationSettings {
    std::vector<Stereo> history;
    std::size_t pos = 0, filled = 0;
    double rate;
    unsigned tail = 0;
    double left = 0, right = 0, secondL = 0, secondR = 0;
    Stereo low;
    void setTimes();
    void program(unsigned value);
    void parameter(unsigned id, unsigned value);
    float tap(double distance, float Stereo::*side) const;
    Stereo delay(Stereo in);
    bool enabled() const { return type >= 5 && type <= 8; }

public:
    explicit Variation(double sampleRate);
    const VariationSettings &settings() const { return *this; }
    void restore(const VariationSettings &settings);
    void reset();
    void clear();
    void set(unsigned address, unsigned value);
    bool hasTail() const { return tail != 0; }
    bool connected() const { return enabled() && (system || part != 127); }
    bool inserts(unsigned channel) const { return !system && part == channel && enabled(); }
    void apply(float send, float insertL, float insertR, float &room, float &chorus, float &l, float &r);
};

} // namespace neiro
