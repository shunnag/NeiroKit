// SPDX-License-Identifier: MIT
#pragma once

#include "Part.hpp"
#include "Resampler.hpp"
#include "Variation.hpp"
#include <algorithm>
#include <cmath>

namespace neiro {

struct Envelope {
    enum Stage { delay, attack, hold, decay, sustain, release, done };
    Stage stage = done;
    int remaining = 0, attackFrames = 0, holdFrames = 0, decayFrames = 0, releaseFrames = 0;
    float level = 0, target = 0, delta = 0, multiplier = 1;
    bool isVolume = false;

    void start(double rate, const float *gen, int key, bool volume);
    void setRelease(double rate, float timecents);
    void finish(int fastFrames = 0);
    void advance();
    // Caller stops at the next stage boundary. Keep the rounding of next().
    void move(size_t n) {
        if (!remaining) return;
        remaining -= int(n);
        if (delta == 0 && multiplier == 1) return;
        for (size_t i = 0; i < n; ++i) level = level * multiplier + delta;
    }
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
    float process(float x) { return bypass ? x : processActive(x); }
    float processActive(float x) {
        double y = b0 * (x + 2 * x1 + x2) - a1 * y1 - a2 * y2;
        x2 = x1; x1 = x; y2 = y1; y1 = y;
        return static_cast<float>(y);
    }
};

struct LFO {
    double speed = 0;
    int delayFrames = 0;
    void setup(double rate, float delay, float frequency);
    float value(uint64_t frame) const {
        if (frame <= static_cast<uint64_t>(delayFrames)) return 0;
        double cycle = (frame - delayFrames) * speed + 0.25;
        return float(1 - 4 * std::abs(cycle - std::floor(cycle) - 0.5));
    }
};

// Fold controls only until the next event barrier. A custom SF2 modulator
// may connect any of these sources to an unrelated generator.
struct ControlChanges {
    enum : uint8_t { pitch = 1, vibrato = 2, level = 4, all = 0xff };
    uint32_t pending = 0;
    uint8_t fields[32]{};
};

struct Voice {
    const Region *region = nullptr;
    const Preset *preset = nullptr;
    uint64_t note = 0, age = 0;
    int channel = 0, key = 0, pitchKey = 0, velocity = 0;
    bool pressed = false, sostenuto = false, dirtied = false, wrapped = false, steady = false;
    unsigned fadeFrame = 0, fadeLength = 0;
    double position = 0, stride = 1, cents = 0;
    float left = 0, right = 0, gain = 0, modGain = 1, reverbSend = 0, chorusSend = 0;
    float delaySend = 0, dry = 1, randomPosition = 0;
    double glideCents = 0;
    uint64_t glideFrames = 0;
    DrumKey drumKey;
    bool percussion = false;
    float cutoff = 0, q = 0, filterLFO = 0, filterEnv = 0;
    float controlCutoff = 0, controlMod = 0;
    float pitchEnv = 0, pitchVibrato = 0, pitchLFO = 0, volumeLFO = 0;
    Envelope volume, modulation;
    Resampler resampler;
    Filter filter;
    LFO vibrato, lfo;

    void update(const Channel &ch, double rate, bool initial, uint8_t fields = ControlChanges::all);
    void start(const Channel &ch, const Preset &tone, const Region &r,
               int part, int key, int sampleKey, int velocity,
               uint64_t note, double rate);
    void off() { volume.finish(); modulation.finish(); }
    bool releasing() const { return volume.stage >= Envelope::release; }
    double stepForPitch(double rate, double pitch) const;
    void control(double rate, float env, bool audible);
    void prepareOutput(double rate);
    template<bool audible> float tick(const Bank *bank, double rate);
    size_t render(const Bank &bank, double rate, float *samples, size_t frames);
    void advance(size_t frames, double rate);
};

// Keep slot order, including holes, for mixing and voice stealing. A burst
// of notes can fill empty slots in order without rescanning the same prefix.
struct VoicePool {
    explicit VoicePool(size_t count) : slots(count) {
        for (auto &voice : slots) voice.resampler.prepare();
    }
    std::vector<Voice> slots;
    size_t limit = 0, occupiedPrefix = 0;
    size_t addedBegin = 0, addedEnd = 0;

    auto begin() { return slots.begin(); }
    auto end() { return slots.begin() + limit; }
    auto begin() const { return slots.begin(); }
    auto end() const { return slots.begin() + limit; }
    Voice *allocate(unsigned part, const Preset *tone, const Region &r, uint64_t serial, double rate);
    void trackAdditions() { addedBegin = slots.size(); addedEnd = 0; }
    void include(const Voice *v) {
        size_t index = v - slots.data();
        limit = std::max(limit, index + 1);
        addedBegin = std::min(addedBegin, index);
        addedEnd = std::max(addedEnd, index + 1);
    }
    void trim() {
        occupiedPrefix = 0; // A render, reset or All Sound Off may have freed slots.
        while (limit && !slots[limit - 1].region) --limit;
    }
};

struct Mix {
    static constexpr size_t blockSize = 64;
    float left[blockSize]{}, right[blockSize]{};
    float insertL[blockSize]{}, insertR[blockSize]{};
    float room[blockSize]{}, chorus[blockSize]{}, delay[blockSize]{};
    unsigned sends = 0; // 0 dry, 1 through reverb, 2 through chorus, 3 all

    template<unsigned last>
    void add(const Voice &v, const float *samples, size_t n, bool insert);
};

// Delay storage is sized once for the output rate, off the render path.
class Effects {
    struct Line {
        std::vector<float> samples;
        size_t pos = 0;
        float damp = 0;
        void clear();
        float tap(double distance) const;
    };

    std::array<Line, 4> room;
    Line chorusLine, delayLine;
    size_t delayFilled = 0;
    void clearShared();
    float delayed(float input, float &left, float &right);
    double rate, phase = 0;
    unsigned tail = 0;
    bool chorusStarted = false;
public:
    Variation variation;
    // Raw controls are needed for independent mode, time and level messages.
    std::array<uint8_t, 3> mtReverb{0, 5, 3};
    struct Settings {
        float roomLevel = 1, chorusLevel = 1, feedback = 1;
        float chorusToRoom = 0, chorusToDelay = 0, delayToRoom = 0;
        float chorusRate = 0.65f, chorusDepth = 0.003f, chorusDelay = 0.016f, chorusFeedback = 0;
        float delayLevel = 1, delayTime = 0.34f, delayFeedback = 0.25f;
        float leftRatio = 1.f / 24, rightRatio = 1.f / 24;
        float centerLevel = 1, leftLevel = 0, rightLevel = 0;
        float returnPan = 0, chorusPan = 0;
        bool delayEnabled = false;
        uint8_t reverbType = 1, chorusType = 0x41;
    } settings;

    explicit Effects(double rate);
    bool hasTail() const { return tail || variation.hasTail(); }
    void clear();
    void apply(Mix &mix, size_t frames);
    void reset(unsigned profile, bool dual);
    void setMTReverb(const std::array<uint8_t, 3> &values);
    void gsParameter(unsigned address, unsigned value);
    void xgParameter(unsigned address, unsigned value);
};

struct MIDIStream {
    uint8_t running = 0, first = 0;
    bool pending = false, exclusive = false, overflow = false;
    std::array<uint8_t, 1024> sysex{};
    size_t length = 0;
};

struct Module {
    Effects effects;
    uint8_t profile = NEIRO_AUTO;
    float master = 1, attenuation = 1, pan = 0, tuning = 0;
    int transpose = 0;
    explicit Module(double rate) : effects(rate) {}
    void reset(uint8_t profile, bool dual);
};

} // namespace neiro

struct NeiroSynth {
    std::shared_ptr<const neiro::Bank> bank;
    neiro::ToneMap mapping;
    double rate;
    float gain = 0.5f;
    uint8_t preferred = NEIRO_AUTO, device = 0;
    bool dual = false;
    bool skipping = false;
    std::array<neiro::Channel, 32> channels;
    std::array<neiro::Module, 2> modules;
    std::array<neiro::MIDIStream, 2> streams;
    std::array<neiro::DrumSetup, 4> sharedDrums;
    std::array<neiro::DrumSetup, 32> localDrums;
    neiro::VoicePool voices;
    uint64_t noteSerial = 0;

    NeiroSynth(const NeiroBank &source, double rate, unsigned polyphony);
    bool silent() const {
        return !voices.limit && !modules[0].effects.hasTail() && (!dual || !modules[1].effects.hasTail());
    }
    unsigned bus(unsigned part) const { return dual ? part / 16 : 0; }
    uint8_t mode(unsigned part) const { return modules[bus(part)].profile; }
    void reset();
    void initialize(unsigned port, uint8_t profile, bool keepDefaults);
    void initMT32(unsigned part);
    const neiro::Preset *mt32Rhythm(const neiro::Channel &ch, int &sampleKey) const;
    uint8_t gsProfile() const;
    void choose(unsigned part, unsigned program);
    void setRhythm(unsigned part, unsigned rhythm);
    void setInput(unsigned part, unsigned input);
    void tune(unsigned port);
    void noteOn(unsigned part, int key, int velocity);
    void noteOff(unsigned part, int key);
    void controllers(unsigned part, unsigned cc, unsigned data, neiro::ControlChanges *changes = nullptr);
    void dataEntry(unsigned part, unsigned cc, unsigned data);
    void drumParameter(neiro::DrumSetup &setup, unsigned note, unsigned id, unsigned value);
    void update(unsigned part, neiro::ControlChanges *changes = nullptr, uint8_t fields = neiro::ControlChanges::all);
    void release(unsigned part, bool ignorePedals);
    void message(unsigned port, uint8_t status, uint8_t a, uint8_t b, neiro::ControlChanges *changes = nullptr);
    void systemExclusive(unsigned port);
    void mt32Message(unsigned port, unsigned high, unsigned mid, unsigned low,
                     const uint8_t *data, size_t length);
    void gsMessage(unsigned port, unsigned high, unsigned mid, unsigned low,
                   const uint8_t *data, size_t length);
    void xgMessage(unsigned port, unsigned high, unsigned mid, unsigned low,
                   const uint8_t *data, size_t length);
    void write(unsigned port, uint8_t byte);
    template<size_t stride, bool add>
    void render(float *left, float *right, size_t frames);
};
