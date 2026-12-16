// SPDX-License-Identifier: MIT
#pragma once

#include "Bank.hpp"
#include "Resampler.hpp"
#include <algorithm>
#include <cmath>

namespace neiro {

struct Channel {
    std::array<uint8_t, 128> cc{}, pressure{};
    uint8_t aftertouch = 0, program = 0, rpnMSB = 127, rpnLSB = 127;
    int bend = 8192, bendSemitones = 2, bendCents = 0, fine = 8192, coarse = 64;
    bool drums = false;
    const Preset *preset = nullptr;

    Channel() { cc[7] = 100; cc[10] = 64; cc[11] = 127; }
};

struct Envelope {
    enum Stage { delay, attack, hold, decay, sustain, release, done };
    Stage stage = done;
    int remaining = 0, attackFrames = 0, holdFrames = 0, decayFrames = 0, releaseFrames = 0;
    float level = 0, target = 0, delta = 0, multiplier = 1;
    bool isVolume = false;

    void start(double rate, const float *gen, int key, bool volume);
    void finish(int fastFrames = 0);
    void advance();
    float next() {
        while (remaining == 0 && stage != sustain && stage != done) advance();
        float result = level;
        if (remaining > 0) {
            level = level * multiplier + delta;
            --remaining;
        }
        return result;
    }
};

struct Filter {
    double x1 = 0, x2 = 0, y1 = 0, y2 = 0;
    double b0 = 1, a1 = 0, a2 = 0;
    float previousCutoff = -1, previousQ = -1;
    bool bypass = true;

    void configure(double sampleRate, float cents, float q);
    float process(float x) {
        if (bypass) return x;
        double y = b0 * (x + 2 * x1 + x2) - a1 * y1 - a2 * y2;
        x2 = x1; x1 = x; y2 = y1; y1 = y;
        return static_cast<float>(y);
    }
};

struct LFO {
    double speed = 0;
    int delayFrames = 0;
    void setup(double rate, float delay, float frequency);
    float value(uint64_t frame) const;
};

struct Voice {
    const Region *region = nullptr;
    const Preset *preset = nullptr;
    uint64_t note = 0, age = 0;
    int channel = 0, key = 0, pitchKey = 0, velocity = 0;
    bool pressed = false, sostenuto = false, dirtied = false, wrapped = false;
    double position = 0, stride = 1, cents = 0;
    float left = 0, right = 0, gain = 0, modGain = 1, reverbSend = 0, chorusSend = 0;
    float cutoff = 0, q = 0, filterLFO = 0, filterEnv = 0;
    float pitchEnv = 0, pitchVibrato = 0, pitchLFO = 0, volumeLFO = 0;
    Envelope volume, modulation;
    Resampler resampler;
    Filter filter;
    LFO vibrato, lfo;

    void update(const Channel &ch, double rate, bool initial);
    void start(const Channel &ch, const Region &r, int part, int key, int velocity,
               uint64_t note, double rate);
    void off() { volume.finish(); modulation.finish(); }
    bool releasing() const { return volume.stage >= Envelope::release; }
    void control(double rate, float env);
    float next(const Bank &bank, double rate);
};

// Delay storage is sized once for the output rate, off the render path.
class Effects {
    struct Line {
        std::vector<float> samples;
        size_t pos = 0;
        float damp = 0;
        void clear();
        float comb(float sample, float feedback);
        float tap(double distance) const;
    };

    std::array<Line, 4> room;
    Line chorusLine;
    double rate, phase = 0;
    unsigned tail = 0;
public:
    explicit Effects(double rate);
    void clear();
    void apply(float reverbIn, float chorusIn, float &left, float &right);
};

struct MIDIStream {
    uint8_t running = 0, first = 0;
    bool pending = false, exclusive = false, overflow = false;
    std::array<uint8_t, 256> sysex{};
    size_t length = 0;
};

} // namespace neiro

struct NeiroSynth {
    std::shared_ptr<const neiro::Bank> bank;
    double rate;
    float gain = 0.5f, master = 1;
    std::array<neiro::Channel, 16> channels;
    std::vector<neiro::Voice> voices;
    neiro::Effects effects;
    neiro::MIDIStream stream;
    uint64_t noteSerial = 0;
    bool xg = false;

    NeiroSynth(const NeiroBank &source, double rate, unsigned polyphony);
    void reset();
    void choose(unsigned part, unsigned program);
    void noteOn(unsigned part, int key, int velocity);
    void noteOff(unsigned part, int key);
    void controllers(unsigned part, unsigned cc, unsigned data);
    void update(unsigned part);
    void release(unsigned part, bool ignorePedals);
    void message(uint8_t status, uint8_t a, uint8_t b);
    void systemExclusive();
    void write(uint8_t byte);
    void render(float *pcm, size_t frames);
};
