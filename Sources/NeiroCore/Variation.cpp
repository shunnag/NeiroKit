// SPDX-License-Identifier: MIT
#include "Variation.hpp"
#include <algorithm>
#include <cmath>

namespace neiro {

Variation::Variation(double sampleRate)
    : history(std::size_t(sampleRate * 0.715) + 2), rate(sampleRate) {
    reset();
}

void Variation::clear() {
    // Invalidate taps without touching or reallocating the delay memory.
    pos = filled = tail = 0;
    low = {};
}

void Variation::reset() {
    system = false;
    part = 127;
    level = 1;
    pan = toRoom = toChorus = 0;
    program(5);
}

void Variation::restore(const VariationSettings &settings) {
    clear();
    static_cast<VariationSettings &>(*this) = settings;
    setTimes();
}

void Variation::setTimes() {
    auto frames = [this](unsigned time) { return std::max(1., time * rate / 10000.); };
    left = frames(times[0]);
    right = frames(times[1]);
    secondL = frames(times[2]);
    secondR = frames(times[3]);
}

void Variation::program(unsigned value) {
    clear();
    type = value;
    // Native defaults. Times are converted to fractional sample positions.
    if (type >= 7) times = {2500, 3300, 1250, 1650};
    else times = {2500, 3750, 3400, 3750};
    setTimes();
    feedback = {0.25f, 0.25f};
    extra = type == 7 ? 0.5f : 1.f;
    inputs = 2;
    dry = wet = damping = 1;
}

void Variation::parameter(unsigned id, unsigned value) {
    // Variation parameters 1..10 use two MIDI bytes, even for 7-bit controls.
    bool time = id == 1 || (type == 7 ? (id == 3 || id == 6 || id == 7) :
                            (id == 2 || (type <= 6 && (id == 3 || id == 4))));
    if (time && (!value || value > (type >= 7 ? 3550u : 7150u))) return;
    if (!time && value > 127) return;
    if (time) {
        unsigned tap = type == 7 ? (id == 1 ? 0 : id == 3 ? 1 : id - 4) : id - 1;
        times[tap] = uint16_t(value);
        setTimes();
        return;
    }
    const float amount = (int(value) - 64) / 68.f;
    if (id == 10 && value) {
        dry = std::min(1.f, (127 - value) / 63.f);
        wet = std::min(1.f, (value - 1) / 63.f);
    } else if (id == (type == 5 ? 7 : type == 6 ? 6 : 5)) {
        if (value >= 1 && value <= 10) damping = value * 0.1f;
    } else if (type == 5 || type == 6) {
        if (id == 5 && value) feedback = {amount, amount};
        if (id == 6 && type == 5) extra = value / 127.f;
    } else if (type == 7) {
        if (id == 2 && value) feedback.l = amount;
        if (id == 4 && value) feedback.r = amount;
        if (id == 8) extra = value / 127.f;
    } else if (type == 8) {
        if (id == 3 && value) feedback = {amount, amount};
        if (id == 4 && value <= 2) inputs = value;
    }
}

void Variation::set(unsigned address, unsigned value) {
    if (address >= 0x42 && address <= 0x54 && !(address & 1)) {
        parameter((address - 0x40) / 2, value);
        return;
    }
    switch (address) {
        // Unknown algorithms and subtypes bypass the block.
        case 0x40: program((value & 127) ? 0 : value >> 7); break;
        case 0x56: level = value / 64.f; break;
        case 0x57: if (value) pan = (int(value) - 64) / 63.f; break;
        case 0x58: toRoom = value / 64.f; break;
        case 0x59: toChorus = value / 64.f; break;
        case 0x5a:
            if (value <= 1 && system != bool(value)) { system = value; clear(); }
            break;
        case 0x5b:
            if ((value < 32 || value == 127) && part != value) {
                part = value;
                if (!system) clear();
            }
            break;
    }
}

float Variation::tap(double distance, float Stereo::*side) const {
    auto whole = std::size_t(distance);
    if (whole > filled) return 0;
    auto i = pos >= whole ? pos - whole : pos + history.size() - whole;
    float newer = history[i].*side;
    float older = whole == filled ? 0 : history[i ? i - 1 : history.size() - 1].*side;
    return newer + (older - newer) * float(distance - whole);
}

Variation::Stereo Variation::delay(Stereo in) {
    Stereo out, loop;
    if (type == 5) { // L, C, R taps with one feedback time
        in.l = 0.5f * (in.l + in.r);
        float center = tap(secondL, &Stereo::l) * extra;
        out = {tap(left, &Stereo::l) + center, tap(right, &Stereo::l) + center};
        loop.l = tap(secondR, &Stereo::l);
    } else if (type == 6) { // L, R with independent feedback delays
        out = {tap(left, &Stereo::l), tap(right, &Stereo::r)};
        loop = {tap(secondL, &Stereo::l), tap(secondR, &Stereo::r)};
    } else if (type == 7) { // Echo with two output taps per side
        loop = {tap(left, &Stereo::l), tap(right, &Stereo::r)};
        out = {loop.l + extra * tap(secondL, &Stereo::l),
               loop.r + extra * tap(secondR, &Stereo::r)};
    } else { // Cross delay. The first tap travels to the opposite speaker.
        if (inputs == 0) in.r = 0;
        if (inputs == 1) in.l = 0;
        out = loop = {tap(right, &Stereo::r), tap(left, &Stereo::l)};
    }
    low.l += damping * (loop.l - low.l);
    low.r += damping * (loop.r - low.r);
    history[pos] = {in.l + feedback.l * low.l, in.r + feedback.r * low.r};
    if (++pos == history.size()) pos = 0;
    if (filled < history.size()) ++filled;
    return out;
}

void Variation::apply(float send, float insertL, float insertR, float &room,
                      float &chorus, float &l, float &r) {
    if (!enabled() || (!system && part == 127)) return;
    Stereo in = system ? Stereo{send, send} : Stereo{insertL, insertR};
    if (in.l || in.r) tail = unsigned(rate * 10);
    if (!tail) return;
    Stereo out = delay(in);
    if (system) {
        out.l *= 0.5f * level * std::min(1.f, 1 - pan);
        out.r *= 0.5f * level * std::min(1.f, 1 + pan);
        float sum = (out.l + out.r) * 0.5f;
        room += sum * toRoom;
        chorus += sum * toChorus;
        l += out.l;
        r += out.r;
    } else {
        l += in.l * dry + out.l * wet * 0.5f;
        r += in.r * dry + out.r * wet * 0.5f;
    }
    if (--tail == 0) clear();
}

} // namespace neiro
