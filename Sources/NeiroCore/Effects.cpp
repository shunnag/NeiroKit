// SPDX-License-Identifier: MIT
#include "Synth.hpp"

namespace neiro {

Effects::Effects(double sampleRate) : rate(sampleRate), variation(sampleRate) {
    // Staggered short reflections with independent damped feedback paths.
    constexpr double seconds[] = {0.0297, 0.0371, 0.0411, 0.0437};
    for (size_t i = 0; i < room.size(); ++i)
        room[i].samples.resize(size_t(rate * seconds[i]) | 1);
    chorusLine.samples.resize(size_t(rate * 0.06));
    // The GS side taps allow a ratio of up to 5 times the center delay.
    delayLine.samples.resize(size_t(rate * 5) + 2);
}

void Effects::Line::clear() {
    std::fill(samples.begin(), samples.end(), 0);
    pos = 0;
    damp = 0;
}

float Effects::Line::tap(double distance) const {
    distance = std::clamp(distance, 1., double(samples.size() - 1));
    double index = pos + double(samples.size()) - distance;
    size_t i = size_t(index);
    float frac = float(index - i);
    // Distance is clamped to one revolution, so at most one wrap is possible.
    if (i >= samples.size()) i -= samples.size();
    size_t j = i + 1 == samples.size() ? 0 : i + 1;
    return samples[i] + (samples[j] - samples[i]) * frac;
}

void Effects::clear() {
    variation.clear();
    clearShared();
}

void Effects::clearShared() {
    for (auto &line : room) line.clear();
    chorusLine.clear();
    chorusStarted = false;
    delayLine.pos = delayFilled = 0; // Invalidate old taps without clearing five seconds of audio.
    phase = 0;
    tail = 0;
}

void Effects::reset(unsigned profile, bool dual) {
    clear();
    variation.reset();
    settings = Settings{};
    mtReverb = {0, 5, 3};
    settings.delayEnabled = !dual && (profile == NEIRO_SC88 || profile == NEIRO_SC88_PRO ||
                                     profile == NEIRO_SC55_MAP);
    if (profile == NEIRO_MT32) setMTReverb(mtReverb);
}

namespace {
float comb(float &point, float &damp, float input, float feedback) {
    float out = point;
    damp += 0.55f * (out - damp);
    point = input + damp * feedback;
    return out;
}

void mixReturn(float a, float b, float pan, float &left, float &right) {
    left += a * std::min(1.f, 1 - pan);
    right += b * std::min(1.f, 1 + pan);
}
} // namespace

float Effects::delayed(float input, float &left, float &right) {
    const auto &s = settings;
    if (!s.delayEnabled || (!input && !delayFilled)) return 0;
    auto tap = [&](double time) {
        double frames = std::max(1., rate * time);
        return frames <= delayFilled ? delayLine.tap(frames) : 0.f;
    };
    float center = tap(s.delayTime);
    float l = tap(s.delayTime * s.leftRatio);
    float r = tap(s.delayTime * s.rightRatio);
    delayLine.samples[delayLine.pos] = input + center * s.delayFeedback;
    if (++delayLine.pos == delayLine.samples.size()) delayLine.pos = 0;
    if (delayFilled < delayLine.samples.size()) ++delayFilled;
    l = (center * s.centerLevel + l * s.leftLevel) * (0.5f * s.delayLevel);
    r = (center * s.centerLevel + r * s.rightLevel) * (0.5f * s.delayLevel);
    left += l;
    right += r;
    return (l + r) * 0.5f;
}

void Effects::apply(Mix &mix, size_t frames) {
    const auto &s = settings;
    constexpr double tau = 6.283185307179586;
    const double phaseStep = tau * s.chorusRate / rate;
    const auto lifetime = unsigned(rate * (s.delayEnabled ? 10 : 4));
    const bool connected = variation.connected();
    auto advancePhase = [&] {
        phase += phaseStep;
        if (phase >= tau) phase -= tau;
    };
    auto reflect = [&](auto step, float &left, float &right) {
        float a = step(0, 0.76f * s.feedback), b = step(1, 0.71f * s.feedback);
        float c = step(2, 0.68f * s.feedback), d = step(3, 0.66f * s.feedback);
        float gain = s.reverbType ? 0.17f * s.roomLevel : 0;
        mixReturn(gain * (a + b - c + d), gain * (a - b + c + d), s.returnPan, left, right);
    };
    // For reverb alone the other lines are empty and the room cannot
    // expire within this block. Advance the chorus clock in sample order
    // so switching on CC93 later has exactly the original phase.
    if (mix.sends <= 1 && tail > frames && !chorusStarted && !delayFilled &&
        !connected && mtReverb[0] != 3) {
        // Run to the nearest wrap, keeping each line's damping state in
        // registers. The accumulator order is identical to the general path.
        std::array<float, 4> damp;
        for (size_t k = 0; k < room.size(); ++k) damp[k] = room[k].damp;
        for (size_t offset = 0; offset < frames;) {
            size_t n = frames - offset;
            for (auto &line : room) n = std::min(n, line.samples.size() - line.pos);
            for (size_t j = 0; j < n; ++j) {
                size_t i = offset + j;
                float in = mix.room[i];
                if (in) tail = lifetime;
                advancePhase();
                reflect([&](size_t k, float feedback) {
                    auto &line = room[k];
                    return comb(line.samples[line.pos + j], damp[k], in, feedback);
                }, mix.left[i], mix.right[i]);
                --tail;
            }
            for (auto &line : room) {
                line.pos += n;
                if (line.pos == line.samples.size()) line.pos = 0;
            }
            offset += n;
        }
        for (size_t k = 0; k < room.size(); ++k) room[k].damp = damp[k];
        chorusLine.pos += frames;
        if (chorusLine.pos >= chorusLine.samples.size()) chorusLine.pos -= chorusLine.samples.size();
        return;
    }

    for (size_t i = 0; i < frames; ++i) {
        auto &left = mix.left[i], &right = mix.right[i];
        float reverbIn = mix.room[i], chorusIn = mix.chorus[i], delayIn = mix.delay[i];
        if (connected)
            variation.apply(delayIn, mix.insertL[i], mix.insertR[i], reverbIn, chorusIn, left, right);
        if (mtReverb[0] == 3) {
            delayIn = reverbIn;
            reverbIn = 0;
        }
        if (reverbIn || chorusIn || (s.delayEnabled && delayIn))
            tail = lifetime;
        if (!tail) continue;
        // Once started, keep processing even after CC93 falls to zero.
        if (chorusStarted || chorusIn) {
            chorusStarted = true;
            double modulation = std::sin(phase) * s.chorusDepth;
            float cl = chorusLine.tap(rate * (s.chorusDelay + modulation));
            float cr = chorusLine.tap(rate * (s.chorusDelay + 0.003 - modulation));
            float chorus = (cl + cr) * 0.5f;
            chorusLine.samples[chorusLine.pos] = chorusIn + chorus * s.chorusFeedback;
            float chorusGain = s.chorusType ? 0.45f * s.chorusLevel : 0;
            mixReturn(chorusGain * cl, chorusGain * cr, s.chorusPan, left, right);
            reverbIn += chorus * chorusGain * s.chorusToRoom;
            delayIn += chorus * chorusGain * s.chorusToDelay;
        }
        if (++chorusLine.pos == chorusLine.samples.size()) chorusLine.pos = 0;
        advancePhase();
        if (s.delayEnabled) reverbIn += delayed(delayIn, left, right) * s.delayToRoom;
        reflect([&](size_t k, float feedback) {
            auto &line = room[k];
            float out = comb(line.samples[line.pos], line.damp, reverbIn, feedback);
            if (++line.pos == line.samples.size()) line.pos = 0;
            return out;
        }, left, right);
        if (--tail == 0) clearShared();
    }
}

} // namespace neiro
