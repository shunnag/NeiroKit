// SPDX-License-Identifier: MIT
#include "Synth.hpp"

namespace neiro {

namespace {
// SF2 source operators use a 7-bit index followed by CC, direction, polarity,
// and curve. Negative concave is the usual velocity/volume attenuation curve.
float source(uint16_t op, const Channel &ch, const Voice &v) {
    if (!op) return 1;
    float n = 0, center = 64, top = 127;
    if (op & 128) n = ch.cc[op & 127];
    else switch (op & 127) {
        case 2: n = v.velocity; break;
        case 3: n = v.pitchKey; break;
        case 10: n = ch.pressure[v.key]; break;
        case 13: n = ch.aftertouch; break;
        case 14: n = ch.bend; top = 16383; center = 8192; break;
        case 16: n = ch.bendSemitones + ch.bendCents * 0.01f; break;
        default: return 0;
    }
    bool reverse = (op & 256) != 0, bipolar = (op & 512) != 0;
    float x = bipolar ? (n - center) / (n < center ? center : top - center) : n / top;
    if (reverse) x = bipolar ? -x : 1 - x;
    float a = std::min(1.f, std::abs(x));
    auto concave = [](float a) { return a >= 1 ? 1.f : std::min(1.f, -std::log10(1 - a) * (40.f / 96.f)); };
    switch (op >> 10) {
        case 0: return x;
        case 1: return std::copysign(concave(a), x);
        case 2: return std::copysign(1 - concave(1 - a), x);
        case 3: return bipolar ? (x < 0 ? -1.f : 1.f) : (x < 0.5f ? 0.f : 1.f);
        default: return 0;
    }
}
} // namespace

void Voice::update(const Channel &ch, double rate, bool initial) {
    float g[generatorCount];
    std::copy(region->gen.begin(), region->gen.end(), g);
    for (const auto &m : region->modulators) {
        if (m.transform != 0 && m.transform != 2) continue;
        float value = source(m.source, ch, *this) * source(m.amountSource, ch, *this);
        if (m.transform == 2) value = std::abs(value);
        // A full bipolar pan sweep covers 1000 units, centered at 0.
        if (m.source == 0x028a && m.destination == pan) value *= 0.5f;
        g[m.destination] += value * m.amount;
    }
    cents = (pitchKey - region->gen[rootKey]) * std::clamp(g[scaleTuning], 0.f, 1200.f)
            + region->correction + g[coarseTune] * 100 + g[fineTune]
            + (ch.coarse - 64) * 100 + (ch.fine - 8192) * (100.0 / 8192);
    pitchVibrato = g[vibLFOPitch];
    pitchLFO = g[modLFOPitch];
    pitchEnv = g[modEnvPitch];
    volumeLFO = g[modLFOVolume];
    filterEnv = g[modEnvFilter];
    filterLFO = g[modLFOFilter];
    cutoff = g[filterCutoff];
    q = g[filterQ];
    float angle = (std::clamp(g[pan], -500.f, 500.f) + 500.f) * 0.00157079632679f;
    left = std::cos(angle);
    right = std::sin(angle);
    gain = std::pow(10.f, -std::clamp(g[attenuation], 0.f, 1440.f) / 200.f);
    reverbSend = std::clamp(g[reverb] / 1000.f, 0.f, 1.f);
    chorusSend = std::clamp(g[chorus] / 1000.f, 0.f, 1.f);
    lfo.setup(rate, g[modLFODelay], g[modLFOFrequency]);
    vibrato.setup(rate, g[vibLFODelay], g[vibLFOFrequency]);
    if (initial) {
        volume.start(rate, g, pitchKey, true);
        modulation.start(rate, g, pitchKey, false);
    }
    dirtied = true;
}

void Voice::start(const Channel &ch, const Region &r, int part, int k, int vel,
                  uint64_t serial, double rate) {
    *this = Voice{};
    region = &r;
    preset = ch.preset;
    position = r.begin;
    channel = part;
    note = serial;
    key = k;
    pitchKey = (r.gen[forcedKey] >= 0 && r.gen[forcedKey] <= 127) ? r.gen[forcedKey] : k;
    velocity = (r.gen[forcedVelocity] >= 0 && r.gen[forcedVelocity] <= 127) ? r.gen[forcedVelocity] : vel;
    pressed = true;
    update(ch, rate, true);
}

void Voice::control(double rate, float env) {
    float mod = lfo.value(age);
    double pitch = cents + pitchVibrato * vibrato.value(age) + pitchLFO * mod + pitchEnv * env;
    stride = (region->sampleRate / rate) * std::exp2(std::clamp(pitch, -24000., 24000.) / 1200);
    modGain = volumeLFO ? std::pow(10.f, std::clamp(mod * volumeLFO, -960.f, 120.f) / 200.f) : 1;
    filter.configure(rate, cutoff + filterEnv * env + filterLFO * mod, q);
    dirtied = false;
}

float Voice::next(const Bank &bank, double rate) {
    float amplitude = volume.next();
    if (volume.stage == Envelope::done) { region = nullptr; return 0; }
    if (volume.stage == Envelope::delay) return 0;
    float env = modulation.next();
    // Anchor control updates to the voice clock, independent of host buffer size.
    if (dirtied || (age & 15) == 0) control(rate, env);
    ++age;
    const Region &r = *region;
    int mode = r.gen[modes] & 3;
    bool loop = mode == 1 || (mode == 3 && !releasing());
    if (loop && position >= r.loopEnd) {
        double length = r.loopEnd - r.loopBegin;
        position = r.loopBegin + std::fmod(position - r.loopBegin, length);
    }
    if (position >= r.end) { region = nullptr; return 0; }
    uint32_t i = static_cast<uint32_t>(position);
    uint32_t j = (loop && i + 1 == r.loopEnd) ? r.loopBegin : i + 1;
    float a = bank.sample(i), b = j < r.end ? bank.sample(j) : 0.f;
    float sample = a + (b - a) * float(position - i);
    position += stride;
    return filter.process(sample) * gain * amplitude * modGain;
}

} // namespace neiro
