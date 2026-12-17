// SPDX-License-Identifier: MIT
#include "Synth.hpp"

using namespace neiro;

namespace {
// Zero-based GM substitutes chosen by instrument family. The source
// addresses are the factory programs in the CM-32L manual, pp. 11–13.
// The mapping is a fallback, never a claim to reproduce LA synthesis.
constexpr uint8_t gmTone[] = {
      0,   1,   2,   4,   5,   4,   5,   3, // pianos
     16,  17,  18,  16,  19,  19,  19,  21, // organs
      6,   6,   6,   7,   7,   7,   8,   8, // harpsichord, clavinet, celesta
     62,  63,  62,  63,  38,  39,  38,  39, // synth brass and bass
     88,  90,  52,  92,  97,  99,  98,  54, // pads, glass and voices
     14,  96,  68, 102,  81,  87,  98,  80, // textures and lead
     48,  49,  50,  45,  40,  40,  42,  42, // strings
     43,  46,  46,  24,  25,  27,  26, 104, // contrabass, harp and guitar
     32,  32,  33,  34,  36,  37,  35,  35, // bass
     73,  73,  72,  72,  74,  75,  65,  66, // flutes and saxophones
     64,  67,  71,  71,  68,  69,  70,  22, // reeds
     56,  56,  57,  57,  60,  60,  58,  61, // brass
     61,  11,  11,  98,   9,   9,  14,  13, // bells and mallets
     12, 107, 111,  77,  78,  78,  76,  76, // traditional instruments and wind
     47, 117, 116, 118, 118, 116, 115, 119, // percussion
    115, 112,  55, 124, 123,  87,  98, 103  // effects
};
static_assert(std::size(gmTone) == 128);

bool rhythmKey(int key) {
    return (key >= 35 && key <= 51) || key == 54 || key == 56 ||
           (key >= 60 && key <= 73) || (key >= 75 && key <= 108);
}
} // namespace

Choice ToneMap::mt32(const Request &r) const {
    if (r.kind == NEIRO_DRUM) {
        if (auto kit = bank.find(128, 127)) return {kit, NEIRO_EXACT};
        if (auto kit = bank.find(128, 0)) return {kit, NEIRO_FALLBACK, 0, NEIRO_MISSING_PRESET};
        return {nullptr, NEIRO_SILENT, 0, NEIRO_MISSING_PRESET};
    }
    if (auto p = bank.find(127, r.program)) return {p, NEIRO_EXACT};
    return basic(gmTone[r.program]);
}

void NeiroSynth::initMT32(unsigned part) {
    // Preserve the one-to-one relation between the API's part slots and
    // power-on channels. A receive-channel edit moves input, not the slot.
    constexpr uint8_t programs[] = {0, 68, 48, 95, 78, 41, 3, 110, 122, 0};
    constexpr uint8_t pan[] = {64, 64, 64, 64, 64, 28, 100, 0, 127, 64};
    auto &ch = channels[part];
    const unsigned slot = part % 16;
    if (slot < 1 || slot > 9) {
        ch.input = 64 | (part & 16);
        ch.selection.map = NEIRO_MT32;
        ch.selection.resolution = NEIRO_SILENT;
        return;
    }
    ch.bendSemitones = 12;
    ch.cc[10] = pan[slot];
    ch.receive[bankSelect] = false;
    ch.receive[nonRegistered] = false;
    ch.receive[polyPressure] = false;
    ch.receive[channelPressure] = false;
    if (slot == 9) {
        ch.receive[programChange] = false;
        ch.receive[panCC] = false;
    }
    choose(part, programs[slot]);
}

const Preset *NeiroSynth::mt32Rhythm(const Channel &ch, int &sampleKey) const {
    if (!rhythmKey(sampleKey)) return nullptr;
    // The native kit and explicit drum overrides use CM-32L note numbers.
    if (ch.selection.resolution != NEIRO_FALLBACK) return ch.preset;
    if (sampleKey >= 76) {
        // A GS SFX kit starts the corresponding 33 effects two octaves lower.
        // With a GM-only bank these are silent, avoiding unrelated percussion.
        sampleKey -= 24;
        return bank->find(128, 56);
    }
    if (sampleKey == 35) sampleKey = 36;
    if (sampleKey == 44) sampleKey = 46;
    return ch.preset;
}

// Approximate the four reverb families with the existing stereo room and
// delay lines. The three MIDI controls retain their original discrete values.
void Effects::setMTReverb(const std::array<uint8_t, 3> &values) {
    const auto mode = values[0], time = values[1], level = values[2];
    if (mtReverb[0] != mode) clearShared();
    mtReverb = values;
    auto &s = settings;
    s.delayEnabled = mode == 3;
    s.chorusType = 0;
    s.reverbType = mode == 3 ? 0 : mode + 1;
    s.roomLevel = level / 5.f;
    constexpr float base[] = {0.60f, 0.83f, 0.72f, 0.f};
    s.feedback = base[mode] + time * 0.05f;
    s.delayLevel = level / 7.f;
    s.delayTime = 0.07f + 0.04f * time;
    s.delayFeedback = 0.32f;
    s.leftRatio = 0.64f;
    s.rightRatio = 1.28f;
    s.leftLevel = s.rightLevel = 0.55f;
}

// Model 16h, Data Set 1. The caller has already checked device and checksum.
// A reset can introduce a new song even after another mode's System On.
// Ordinary system edits can select this map only before a mode is known.
// Patch/timbre uploads, display text and ROM writes have no SF2 equivalent.
void NeiroSynth::mt32Message(unsigned port, unsigned high, unsigned mid, unsigned low,
                            const uint8_t *data, size_t length) {
    auto &m = modules[dual ? port : 0];
    if (high == 0x7f) {
        if (preferred == NEIRO_AUTO || preferred == NEIRO_MT32 ||
            m.profile == NEIRO_AUTO || m.profile == NEIRO_MT32)
            initialize(port, NEIRO_MT32, false);
        return;
    }
    if (m.profile != NEIRO_MT32 && m.profile != NEIRO_AUTO) return;
    if (high != 0x10 || mid || low + length > 0x17) return;

    // Validate the whole write before changing playback or the receive map.
    bool supported = false;
    for (size_t i = 0; i < length; ++i) {
        unsigned a = low + unsigned(i), v = data[i];
        if ((a == 1 && v > 3) || ((a == 2 || a == 3) && v > 7) ||
            (a >= 4 && a <= 12 && v > 32) || (a >= 13 && a <= 21 && v > 16) ||
            (a == 22 && v > 100)) return;
        if (a < 4 || a > 12) supported = true;
    }
    if (!supported) return;
    if (m.profile == NEIRO_AUTO) initialize(port, NEIRO_MT32, false);

    auto reverb = m.effects.mtReverb;
    for (size_t i = 0; i < length; ++i) {
        unsigned a = low + unsigned(i), v = data[i];
        if (!a) {
            m.tuning = (int(v) - 64) * (100.f / 128);
            tune(port);
        } else if (a <= 3) {
            reverb[a - 1] = uint8_t(v);
        } else if (a >= 13 && a <= 21) {
            const unsigned part = port * 16 + a - 12;
            const unsigned input = port * 16 + (v == 16 ? 64 : v);
            if (channels[part].input != input) {
                setInput(part, input);
                controllers(part, 121, 0);
            }
        } else if (a == 22) m.master = v / 100.f;
        // 4..12 reserve LA partials. SF2 voice allocation belongs to the host.
    }
    if (reverb != m.effects.mtReverb) m.effects.setMTReverb(reverb);
}
