// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include "ResamplerSpan.hpp"
#include <utility>

namespace neiro {

namespace {
// SF2 source operators use a 7-bit index followed by CC, direction, polarity,
// and curve. Negative concave is the usual velocity/volume attenuation curve.
inline float concave(float a) {
    return a >= 1 ? 1.f : std::min(1.f, -std::log10(1 - a) * (40.f / 96.f));
}

// Velocity, volume and expression share the same 7-bit curve. Evaluate
// its original Float32 expression once, outside the audio thread.
const auto attenuationCurve = [] {
    std::array<float, 128> table{};
    for (size_t i = 0; i < table.size(); ++i) table[i] = std::abs(concave(1 - i / 127.f));
    return table;
}();

inline float source(uint16_t op, const Channel &ch, const Voice &v) {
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
    switch (op >> 10) {
        case 0: return x;
        case 1: return std::copysign(concave(a), x);
        case 2: return std::copysign(1 - concave(1 - a), x);
        case 3: return bipolar ? (x < 0 ? -1.f : 1.f) : (x < 0.5f ? 0.f : 1.f);
        default: return 0;
    }
}

// Constant source operators let the compiler discard unused curve types
// and transformations. Preserve the exact SF2 route order and rounding.
template<size_t I>
inline void applyDefault(uint16_t mask, float *g, const Channel &ch, const Voice &v) {
    if (!(mask & (1u << I))) return;
    constexpr auto m = defaultModulators[I];
    float value;
    if constexpr (m.source == 0x0502) value = attenuationCurve[v.velocity];
    else if constexpr (m.source == 0x0587 || m.source == 0x058b)
        value = attenuationCurve[ch.cc[m.source & 127]];
    else value = source(m.source, ch, v) * source(m.amountSource, ch, v);
    if constexpr (m.source == 0x028a && m.destination == pan) value *= 0.5f;
    g[m.destination] += value * m.amount;
}

template<size_t... I>
void applyDefaults(uint16_t mask, float *g, const Channel &ch, const Voice &v, std::index_sequence<I...>) {
    (applyDefault<I>(mask, g, ch, v), ...);
}
} // namespace

void Voice::update(const Channel &ch, double rate, bool initial, uint8_t fields) {
    float g[generatorCount];
    std::copy(region->gen.begin(), region->gen.end(), g);
    // Sound Blaster hardware drops about 2 dB per 50 stored units. Convert
    // the signed preset + instrument sum to centibels before modulators,
    // which already use true centibels. Clamp only the final attenuation.
    g[attenuation] *= 0.4f;
    applyDefaults(region->defaultMask, g, ch, *this, std::make_index_sequence<std::size(defaultModulators)>{});
    for (const auto &m : region->modulators) {
        if (m.transform != 0 && m.transform != 2) continue;
        float value = source(m.source, ch, *this) * source(m.amountSource, ch, *this);
        if (m.transform == 2) value = std::abs(value);
        // A full bipolar pan sweep covers 1000 units, centered at 0.
        if (m.source == 0x028a && m.destination == pan) value *= 0.5f;
        g[m.destination] += value * m.amount;
    }
    // Controller offsets are relative to each SF2 region. The response
    // curves are native synthesis choices, not measurements of hardware.
    const auto &m = ch.modify;
    if (initial || !region->modulators.empty()) fields = ControlChanges::all;
    if (fields & ControlChanges::pitch) {
        cents = (pitchKey - region->gen[rootKey]) * std::clamp(g[scaleTuning], 0.f, 1200.f)
                + region->correction + g[coarseTune] * 100 + g[fineTune]
                + (ch.coarse - 64) * 100 + (ch.fine - 8192) * (100.0 / 8192)
                + (percussion ? drumKey.coarse * 100 + drumKey.fine :
                   ch.masterCents + ch.shift * 100 + ch.scale[pitchKey % 12]);
        if (ch.detuneHz) {
            double hz = 440 * std::exp2((pitchKey - 69) / 12.);
            cents += 1200 * std::log2(std::max(0.01, 1 + ch.detuneHz / hz));
        }
    }
    if (fields & ControlChanges::vibrato) pitchVibrato = g[vibLFOPitch] + m[vibratoDepth] * 2.f;
    if (fields & ControlChanges::level) {
        if (ch.cc[67] >= 64) g[attenuation] += 30;
        gain = std::pow(10.f, -std::clamp(g[attenuation], 0.f, 1440.f) / 200.f);
        gain *= drumKey.level / 127.f;
        if (!ch.cc[7] || !ch.cc[11]) gain = 0;
    }
    // Refresh the modulation clock at the exact event frame even when
    // only gain changed. Otherwise a controller could shift an LFO by up
    // to one control interval.
    dirtied = true;
    if (fields != ControlChanges::all) return;
    g[filterCutoff] += (m[brightness] + drumKey.cutoff) * 100.f;
    g[filterQ] += (m[resonance] + drumKey.resonance) * 2.f;
    if (ch.cc[67] >= 64) g[filterCutoff] -= 1200;
    g[vibLFOFrequency] += m[vibratoRate] * 25.f;
    auto timeOffset = [&](Generator target, int amount) {
        if (amount > 0 && g[target] <= -32768) g[target] = -12000;
        g[target] += amount * 120.f;
    };
    timeOffset(vibLFODelay, m[vibratoDelay]);
    timeOffset(volAttack, m[attackTime] + drumKey.attack);
    timeOffset(volDecay, m[decayTime] + drumKey.decay);
    timeOffset(volRelease, m[releaseTime] + drumKey.release);
    timeOffset(modAttack, m[attackTime] + drumKey.attack);
    timeOffset(modDecay, m[decayTime] + drumKey.decay);
    timeOffset(modRelease, m[releaseTime] + drumKey.release);

    pitchLFO = g[modLFOPitch];
    pitchEnv = g[modEnvPitch];
    volumeLFO = g[modLFOVolume];
    filterEnv = g[modEnvFilter];
    filterLFO = g[modLFOFilter];
    cutoff = g[filterCutoff];
    q = g[filterQ];
    if (ch.randomPan || !drumKey.pan) g[pan] += randomPosition * 500;
    else g[pan] += (drumKey.pan - 64) * (500.f / 63);
    float angle = (std::clamp(g[pan], -500.f, 500.f) + 500.f) * 0.00157079632679f;
    left = std::cos(angle);
    right = std::sin(angle);
    dry = ch.dry / 127.f;
    reverbSend = std::clamp(g[reverb] / 1000.f, 0.f, 1.f) * (drumKey.reverb / 127.f);
    chorusSend = std::clamp(g[chorus] / 1000.f, 0.f, 1.f) * (drumKey.chorus / 127.f);
    delaySend = (ch.cc[94] / 127.f) * (drumKey.delay / 127.f);
    lfo.setup(rate, g[modLFODelay], g[modLFOFrequency]);
    vibrato.setup(rate, g[vibLFODelay], g[vibLFOFrequency]);
    if (initial) {
        volume.start(rate, g, pitchKey, true);
        modulation.start(rate, g, pitchKey, false);
    } else if (!releasing()) {
        // A release-time edit made while the key is held must apply to
        // the upcoming Note Off without restarting the attack.
        volume.setRelease(rate, g[volRelease]);
        modulation.setRelease(rate, g[modRelease]);
    }
}

void Voice::start(const Channel &ch, const Preset &tone, const Region &r,
                  int part, int k, int sampleKey, int vel,
                  uint64_t serial, double rate) {
    const auto prepared = resampler;
    *this = Voice{};
    resampler = prepared;
    region = &r;
    preset = &tone;
    position = r.begin;
    channel = part;
    note = serial;
    key = k;
    pitchKey = (r.gen[forcedKey] >= 0 && r.gen[forcedKey] <= 127) ? r.gen[forcedKey] : sampleKey;
    velocity = (r.gen[forcedVelocity] >= 0 && r.gen[forcedVelocity] <= 127) ? r.gen[forcedVelocity] : vel;
    percussion = ch.drum != nullptr;
    if (percussion) drumKey = ch.drum->keys[key];
    // Use the note serial so all layers pan together, even after rewind.
    randomPosition = float(uint32_t(serial * 2654435761u) >> 8) / 8388608.f - 1.f;
    int from = ch.portamentoSource >= 0 ? ch.portamentoSource : ch.lastKey;
    if (!percussion && from >= 0 && (ch.cc[65] >= 64 || ch.portamentoSource >= 0) && ch.cc[5]) {
        glideCents = (from - key) * 100.;
        glideFrames = uint64_t(rate * 0.005 * std::exp2(ch.cc[5] / 12.));
    }
    pressed = true;
    update(ch, rate, true);
}

double Voice::stepForPitch(double rate, double pitch) const {
    return (region->sampleRate / rate) * std::exp2(std::clamp(pitch, -24000., 24000.) / 1200);
}

void Voice::control(double rate, float env, bool audible) {
    if (steady && !dirtied) {
        if (audible && fadeLength && !fadeFrame) prepareOutput(rate);
        return;
    }
    bool usesLFO = pitchLFO || filterLFO || volumeLFO;
    float mod = usesLFO ? lfo.value(age) : 0;
    double pitch = cents + (pitchVibrato ? pitchVibrato * vibrato.value(age) : 0)
                   + pitchLFO * mod + pitchEnv * env;
    if (age < glideFrames) pitch += glideCents * (1.0 - double(age) / glideFrames);
    stride = stepForPitch(rate, pitch);
    controlCutoff = cutoff + filterEnv * env + filterLFO * mod;
    controlMod = mod;
    steady = !usesLFO && !pitchVibrato && !pitchEnv && !filterEnv && age >= glideFrames;
    if (audible) prepareOutput(rate);
    dirtied = false;
}

void Voice::prepareOutput(double rate) {
    resampler.setStride(stride);
    modGain = volumeLFO ? std::pow(10.f, std::clamp(controlMod * volumeLFO, -960.f, 120.f) / 200.f) : 1;
    filter.configure(rate, controlCutoff, q);
}

template<bool audible>
float Voice::tick(const Bank *bank, double rate) {
    float amplitude = volume.next();
    if (volume.stage == Envelope::done) { region = nullptr; return 0; }
    float env = modulation.next();
    if (volume.stage == Envelope::delay) { ++age; return 0; }
    // Anchor control updates to the voice clock, independent of host buffer size.
    if (dirtied || (age & 15) == 0) control(rate, env, audible);
    else if (audible && fadeLength && !fadeFrame) prepareOutput(rate);
    ++age;
    const Region &r = *region;
    int mode = r.gen[modes] & 3;
    bool loop = mode == 1 || (mode == 3 && !releasing());
    if (loop && position >= r.loopEnd) {
        wrapped = true;
        double length = r.loopEnd - r.loopBegin;
        position = r.loopBegin + std::fmod(position - r.loopBegin, length);
    }
    if (position >= r.end) { region = nullptr; return 0; }
    if constexpr (!audible) {
        position += stride;
        return 0;
    }
    float sample = resampler.sample(*bank, r, position, loop, wrapped);
    position += stride;
    if (fadeFrame < fadeLength) amplitude *= float(fadeFrame++) / fadeLength;
    return filter.process(sample) * gain * amplitude * modGain;
}

size_t Voice::render(const Bank &bank, double rate, float *samples, size_t frames) {
    // When only vibrato changes the pitch, the steps are independent of
    // the sample and envelope recurrences. Compute the exact control ticks
    // of this request together. A MIDI event always ends the request.
    std::array<double, (Mix::blockSize + 15) / 16> steps;
    const bool vibratoOnly = frames >= 32 && frames <= Mix::blockSize && region && pitchVibrato &&
        !pitchLFO && !pitchEnv && !filterEnv && !filterLFO && !volumeLFO &&
        age >= glideFrames && fadeFrame == fadeLength;
    if (vibratoOnly) {
        for (size_t i = (16 - (age & 15)) & 15; i < frames; i += 16)
            steps[i / 16] = stepForPitch(rate, cents + pitchVibrato * vibrato.value(age + i));
    }
    size_t n = 0;
    while (n < frames && region) {
        size_t count = std::min<size_t>(frames - n, 16 - (age & 15));
        const auto stable = [count](const Envelope &e) {
            return e.stage == Envelope::sustain || e.stage == Envelope::done || e.remaining >= int(count);
        };
        if (count >= 4 && volume.stage != Envelope::done && stable(volume) && stable(modulation) &&
            fadeFrame == fadeLength) {
            if (volume.stage == Envelope::delay) {
                std::fill_n(samples + n, count, 0.f);
                volume.move(count);
                modulation.move(count);
                age += count;
                n += count;
                continue;
            }
            if (dirtied || !(age & 15)) {
                if (vibratoOnly && !dirtied) {
                    stride = steps[n / 16];
                    resampler.setStride(stride);
                } else control(rate, modulation.level, true);
            }
            const int mode = region->gen[modes] & 3;
            const bool loop = mode == 1 || (mode == 3 && !releasing());
            float amp = volume.level;
            auto filtered = [&](float x) {
                float sample = filter.processActive(x) * gain * amp * modGain;
                amp = amp * volume.multiplier + volume.delta;
                return sample;
            };
            // Interleave the serial filter with the next group of sinc reads
            // when the stride is constant or already computed. If it still
            // depends on an envelope, finish the interpolation first.
            bool fused = false;
#if defined(__aarch64__)
            if ((steady || vibratoOnly) && !filter.bypass) {
                // A steady note can proceed to the next envelope boundary.
                // With vibrato, stop at each control tick as well.
                size_t length = steady ? frames - n : count;
                if (volume.remaining) length = std::min(length, size_t(volume.remaining));
                if (modulation.remaining) length = std::min(length, size_t(modulation.remaining));
                fused = resampler.span(bank, *region, position, stride, loop, wrapped, samples + n, length, filtered);
                if (fused) count = length;
            }
#endif
            if (fused || resampler.span(bank, *region, position, stride, loop, wrapped, samples + n, count)) {
                modulation.move(count);
                if (!filter.bypass) {
                    if (!fused) {
                        for (size_t i = n; i < n + count; ++i) samples[i] = filtered(samples[i]);
                    }
                    volume.level = amp;
                } else if (!volume.remaining || (volume.multiplier == 1 && volume.delta == 0)) {
                    for (size_t i = n; i < n + count; ++i) samples[i] = samples[i] * gain * amp * modGain;
                } else {
                    for (size_t i = n; i < n + count; ++i) {
                        samples[i] = samples[i] * gain * amp * modGain;
                        amp = amp * volume.multiplier + volume.delta;
                    }
                    volume.level = amp;
                }
                if (volume.remaining) volume.remaining -= int(count);
                age += count;
                n += count;
                continue;
            }
        }
        const size_t end = n + count;
        while (n < end && region) samples[n++] = tick<true>(&bank, rate);
    }
    return n;
}

void Voice::advance(size_t frames, double rate) {
    // A control step, an envelope transition or a loop wrap needs the same
    // clock work as an audible frame. Batch only the frames between events.
    auto limit = [](const Envelope &e, size_t n) {
        return e.stage == Envelope::sustain || e.stage == Envelope::done
            ? n : std::min(n, size_t(e.remaining));
    };
    while (region && frames) {
        if (volume.stage == Envelope::done) { region = nullptr; break; }
        size_t n = dirtied || !(age & 15) ? 0 : std::min<size_t>(frames, 16 - (age & 15));
        n = limit(modulation, limit(volume, n));
        if (n && volume.stage != Envelope::delay) {
            const int mode = region->gen[modes] & 3;
            const bool loop = mode == 1 || (mode == 3 && !releasing());
            const double end = loop ? region->loopEnd : region->end;
            size_t moved = 0;
            while (moved < n && position < end) { position += stride; ++moved; }
            n = moved;
        }
        if (n) {
            volume.move(n);
            modulation.move(n);
            age += n;
            frames -= n;
        } else {
            tick<false>(nullptr, rate);
            --frames;
        }
    }
    filter.x1 = filter.x2 = filter.y1 = filter.y2 = 0;
    fadeFrame = 0;
    fadeLength = unsigned(std::round(rate * 0.002));
}

} // namespace neiro
