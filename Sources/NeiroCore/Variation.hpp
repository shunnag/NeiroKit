// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace neiro {

// XG Variation can either receive a shared send (CC94) or replace the dry
// path of one part. Only one connection exists, even with two MIDI ports.
class Variation {
    struct Stereo { float l = 0, r = 0; };
    std::vector<Stereo> history;
    std::size_t pos = 0, filled = 0;
    double rate;
    unsigned tail = 0;
    uint8_t type = 5, part = 127, inputs = 2;
    bool system = false;
    float level = 1, pan = 0, toRoom = 0, toChorus = 0;
    float dry = 1, wet = 1, damping = 1, extra = 1;
    double left = 0, right = 0, secondL = 0, secondR = 0;
    Stereo feedback, low;
    void program(unsigned value);
    void parameter(unsigned id, unsigned value);
    float tap(double distance, float Stereo::*side) const;
    Stereo delay(Stereo in);
    bool enabled() const { return type >= 5 && type <= 8; }

public:
    explicit Variation(double sampleRate);
    void reset();
    void clear();
    void set(unsigned address, unsigned value);
    bool inserts(unsigned channel) const { return !system && part == channel && enabled(); }
    void apply(float send, float insertL, float insertR, float &room, float &chorus, float &l, float &r);
};

} // namespace neiro
