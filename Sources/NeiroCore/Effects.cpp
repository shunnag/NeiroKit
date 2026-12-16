// SPDX-License-Identifier: MIT
#include "Synth.hpp"

namespace neiro {

Effects::Effects(double sampleRate) : rate(sampleRate) {
    // Staggered short reflections with independent damped feedback paths.
    constexpr double seconds[] = {0.0297, 0.0371, 0.0411, 0.0437};
    for (size_t i = 0; i < room.size(); ++i)
        room[i].samples.resize(size_t(rate * seconds[i]) | 1);
    chorusLine.samples.resize(size_t(rate * 0.04));
}

void Effects::Line::clear() {
    std::fill(samples.begin(), samples.end(), 0);
    pos = 0;
    damp = 0;
}

float Effects::Line::comb(float input, float feedback) {
    float out = samples[pos];
    damp += 0.55f * (out - damp);
    samples[pos] = input + damp * feedback;
    if (++pos == samples.size()) pos = 0;
    return out;
}

float Effects::Line::tap(double distance) const {
    double index = pos + double(samples.size()) - distance;
    size_t i = size_t(index);
    float frac = float(index - i);
    i %= samples.size();
    size_t j = i + 1 == samples.size() ? 0 : i + 1;
    return samples[i] + (samples[j] - samples[i]) * frac;
}

void Effects::clear() {
    for (auto &line : room) line.clear();
    chorusLine.clear();
    phase = 0;
    tail = 0;
}

void Effects::apply(float reverbIn, float chorusIn, float &left, float &right) {
    if (reverbIn || chorusIn) tail = unsigned(rate * 3);
    if (!tail) return;
    --tail;
    float a = room[0].comb(reverbIn, 0.76f), b = room[1].comb(reverbIn, 0.71f);
    float c = room[2].comb(reverbIn, 0.68f), d = room[3].comb(reverbIn, 0.66f);
    left += 0.17f * (a + b - c + d);
    right += 0.17f * (a - b + c + d);
    constexpr double tau = 6.283185307179586;
    double modulation = std::sin(phase) * 0.003;
    left += 0.45f * chorusLine.tap(rate * (0.016 + modulation));
    right += 0.45f * chorusLine.tap(rate * (0.019 - modulation));
    chorusLine.samples[chorusLine.pos] = chorusIn;
    if (++chorusLine.pos == chorusLine.samples.size()) chorusLine.pos = 0;
    phase += tau * 0.65 / rate;
    if (phase >= tau) phase -= tau;
}

} // namespace neiro
