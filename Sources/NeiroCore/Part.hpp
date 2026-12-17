// SPDX-License-Identifier: MIT
#pragma once

#include "ToneMap.hpp"
#include <bitset>

namespace neiro {

// Common ordering for GS/XG receive switches (GS 40 1x 03, XG 08 nn 30).
enum Receive {
    pitch, channelPressure, programChange, controlChange, polyPressure, notes,
    registered, nonRegistered, modWheel, volumeCC, panCC, expressionCC, holdPedal,
    portamento, sostenutoPedal, softPedal, bankSelect, bankLSB, receiveCount
};

enum Modify { vibratoRate, vibratoDepth, vibratoDelay, brightness, resonance,
              attackTime, decayTime, releaseTime, modifyCount };
enum class Assignment { single, multi, instrument };

// The last request may have been ignored, and CC0/32 may already describe
// the next request. Keep the address that actually selected a sounding tone.
struct ToneAddress {
    enum Source : uint8_t { none, midi, direct } source = none;
    Request request{};
    uint8_t previousLSB = 0;
    uint16_t bank = 0, program = 0;
};

// Drum edits do not modify the shared, immutable SoundFont.
struct DrumKey {
    int8_t coarse = 0, fine = 0;
    uint8_t level = 127, pan = 64, reverb = 127, chorus = 127, delay = 127;
    uint8_t group = 0;
    int8_t cutoff = 0, resonance = 0, attack = 0, decay = 0, release = 0;
    bool noteOn = true, noteOff = true, single = true;
};
struct DrumSetup {
    std::array<DrumKey, 128> keys;
    const Preset *preset = nullptr;
    ToneAddress tone;
};

struct Channel {
    std::array<uint8_t, 128> cc{}, pressure{};
    std::bitset<receiveCount> receive;
    uint8_t input = 0, aftertouch = 0;
    // The most recent selection and the pending CC values are distinct.
    NeiroSelection selection{};
    ToneAddress tone, kitTone;
    uint8_t program = 0, rhythm = 0, mapZero = 3, lastLSB = 0;
    uint8_t kitProgram = 0;
    const Preset *lastKit = nullptr;
    const Preset *preset = nullptr;
    DrumSetup *drum = nullptr;

    uint8_t paramMSB = 127, paramLSB = 127;
    Assignment assignment = Assignment::multi;
    bool nrpn = false, mono = false, randomPan = false;
    int bend = 8192, bendSemitones = 2, bendCents = 0, fine = 8192, coarse = 64;
    int8_t shift = 0;
    float masterCents = 0, detuneHz = 0;
    uint8_t lowKey = 0, highKey = 127, dry = 127, velocityDepth = 64, velocityOffset = 64;
    uint8_t lowVelocity = 0, highVelocity = 127;
    int lastKey = -1, portamentoSource = -1;
    std::array<int8_t, 12> scale{};
    std::array<int8_t, modifyCount> modify{};

    Channel() {
        receive.set();
        cc[7] = 100; cc[10] = 64; cc[11] = 127;
        for (unsigned i = 71; i <= 74; ++i) cc[i] = 64;
    }
};

} // namespace neiro
