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

float Effects::Line::comb(float input, float feedback) {
    float out = samples[pos];
    damp += 0.55f * (out - damp);
    samples[pos] = input + damp * feedback;
    if (++pos == samples.size()) pos = 0;
    return out;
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

void Effects::apply(float reverbIn, float chorusIn, float delayIn, float insertL, float insertR,
                    float &left, float &right) {
    variation.apply(delayIn, insertL, insertR, reverbIn, chorusIn, left, right);
    const auto &s = settings;
    if (mtReverb[0] == 3) {
        delayIn = reverbIn;
        reverbIn = 0;
    }
    if (reverbIn || chorusIn || (s.delayEnabled && delayIn))
        tail = unsigned(rate * (s.delayEnabled ? 10 : 4));
    if (!tail) return;
    constexpr double tau = 6.283185307179586;
    double modulation = std::sin(phase) * s.chorusDepth;
    float cl = chorusLine.tap(rate * (s.chorusDelay + modulation));
    float cr = chorusLine.tap(rate * (s.chorusDelay + 0.003 - modulation));
    float chorus = (cl + cr) * 0.5f;
    chorusLine.samples[chorusLine.pos] = chorusIn + chorus * s.chorusFeedback;
    if (++chorusLine.pos == chorusLine.samples.size()) chorusLine.pos = 0;
    phase += tau * s.chorusRate / rate;
    if (phase >= tau) phase -= tau;
    float chorusGain = s.chorusType ? 0.45f * s.chorusLevel : 0;
    mixReturn(chorusGain * cl, chorusGain * cr, s.chorusPan, left, right);
    reverbIn += chorus * chorusGain * s.chorusToRoom;
    reverbIn += delayed(delayIn + chorus * chorusGain * s.chorusToDelay, left, right) * s.delayToRoom;

    float a = room[0].comb(reverbIn, 0.76f * s.feedback), b = room[1].comb(reverbIn, 0.71f * s.feedback);
    float c = room[2].comb(reverbIn, 0.68f * s.feedback), d = room[3].comb(reverbIn, 0.66f * s.feedback);
    float roomGain = s.reverbType ? 0.17f * s.roomLevel : 0;
    mixReturn(roomGain * (a + b - c + d), roomGain * (a - b + c + d), s.returnPan, left, right);
    if (--tail == 0) clearShared();
}

} // namespace neiro
