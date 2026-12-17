// SPDX-License-Identifier: MIT
#include "Synth.hpp"

namespace neiro {

namespace {
int timeFrames(double rate, float timecents) {
    if (timecents <= -32768) return 0;
    if (timecents <= -12000) return int(std::round(rate / 1024));
    double seconds = std::exp2(std::clamp(timecents, -12000.f, 8000.f) / 1200.);
    return int(std::round(rate * seconds));
}
}

void Envelope::start(double rate, const float *g, int key, bool volume) {
    // The modulation and volume envelopes use the same eight consecutive fields.
    g += volume ? volDelay : modDelay;
    isVolume = volume;
    stage = delay;
    remaining = timeFrames(rate, g[0]);
    level = delta = 0;
    multiplier = 1;
    attackFrames = timeFrames(rate, g[1]);
    holdFrames = timeFrames(rate, g[2] + (60 - key) * g[6]);
    decayFrames = timeFrames(rate, g[3] + (60 - key) * g[7]);
    if (volume) {
        target = std::pow(10.f, -std::clamp(g[4], 0.f, 1440.f) / 200.f);
    } else {
        target = 1 - std::clamp(g[4] / 1000.f, 0.f, 1.f);
    }
    releaseFrames = timeFrames(rate, g[5]);
}

void Envelope::setRelease(double rate, float timecents) {
    releaseFrames = timeFrames(rate, timecents);
}

void Envelope::advance() {
    multiplier = 1;
    delta = 0;
    switch (stage) {
        case delay:
            stage = attack;
            remaining = attackFrames;
            if (remaining) delta = 1.f / remaining;
            break;
        case attack:
            stage = hold;
            level = 1;
            remaining = holdFrames;
            break;
        case hold:
            stage = decay;
            if (isVolume) {
                // SF2 decay is time to fall 100 dB, not time to reach sustain.
                remaining = int(decayFrames * (-std::log10(target) / 5.f));
                if (remaining) multiplier = std::pow(10.f, -5.f / decayFrames);
            } else {
                remaining = int(decayFrames * (1 - target));
                if (remaining) delta = -1.f / decayFrames;
            }
            break;
        case decay: stage = sustain; level = target; break;
        case release: stage = done; level = 0; break;
        case done: case sustain: break;
    }
}

void Envelope::finish(int fastFrames) {
    if (stage == done || (stage == release && !fastFrames)) return;
    stage = release;
    remaining = fastFrames ? fastFrames : releaseFrames;
    if (!remaining || level <= 0) { remaining = 0; advance(); return; }
    delta = 0;
    multiplier = 1;
    if (isVolume) multiplier = std::pow(10.f, -5.f / remaining);
    else delta = -level / remaining;
}

void Filter::configure(double rate, float cents, float q) {
    cents = std::clamp(cents, 1500.f, 13500.f);
    q = std::clamp(q, 0.f, 960.f);
    if (cents == previousCutoff && q == previousQ) return;
    previousCutoff = cents;
    previousQ = q;
    double frequency = 8.1757989156 * std::exp2(cents / 1200.);
    bool off = (cents >= 13500 || frequency >= rate * 0.49) && q == 0;
    if (off != bypass) x1 = x2 = y1 = y2 = 0;
    bypass = off;
    if (off) return;
    constexpr double tau = 6.283185307179586;
    double angle = tau * std::min(0.48, frequency / rate);
    double resonance = std::pow(10., std::min(q, 400.f) / 200.);
    double alpha = std::sin(angle) / (1.41421356237 * resonance);
    double cosine = std::cos(angle);
    double a0 = 1 + alpha;
    b0 = (1 - cosine) / (2 * a0 * std::sqrt(resonance));
    a1 = -2 * cosine / a0;
    a2 = (1 - alpha) / a0;
}

void LFO::setup(double rate, float delay, float frequency) {
    delayFrames = timeFrames(rate, delay);
    const double ratio = frequency == 0 ? 1 : std::exp2(std::clamp(frequency, -16000.f, 4500.f) / 1200.);
    speed = 8.1757989156 * ratio / rate;
}

float LFO::value(uint64_t frame) const {
    if (frame <= static_cast<uint64_t>(delayFrames)) return 0;
    double cycle = (frame - delayFrames) * speed + 0.25;
    return float(1 - 4 * std::abs(cycle - std::floor(cycle) - 0.5));
}

} // namespace neiro
