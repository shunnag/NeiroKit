// SPDX-License-Identifier: MIT
#include "Synth.hpp"

using namespace neiro;

void NeiroSynth::dataEntry(unsigned part, unsigned cc, unsigned value) {
    auto &ch = channels[part];
    if (!ch.receive[ch.nrpn ? nonRegistered : registered]) return;
    if (mode(part) == NEIRO_MT32 &&
        (ch.nrpn || ch.paramMSB || ch.paramLSB || cc != 6 || value > 24)) return;
    if (!ch.nrpn) {
        if (ch.paramMSB != 0) return;
        int delta = cc == 96 ? 1 : cc == 97 ? -1 : 0;
        switch (ch.paramLSB) {
            case 0:
                if (delta) ch.bendSemitones = std::clamp(ch.bendSemitones + delta, 0, 127);
                else if (cc == 6) ch.bendSemitones = value;
                else ch.bendCents = std::min(value, 99u);
                break;
            case 1:
                if (delta) ch.fine = std::clamp(ch.fine + delta, 0, 16383);
                else ch.fine = cc == 6 ? (value << 7) | (ch.fine & 127) : (ch.fine & ~127) | value;
                break;
            case 2:
                if (delta) ch.coarse = std::clamp(ch.coarse + delta, 0, 127);
                else if (cc == 6) ch.coarse = value;
                break;
            default: return;
        }
        update(part);
        return;
    }

    if (cc != 6) return; // The supported NRPNs use Data Entry MSB only.
    if (ch.paramMSB == 1) {
        constexpr uint8_t numbers[] = {8, 9, 10, 32, 33, 99, 100, 102};
        static_assert(sizeof(numbers) == modifyCount);
        for (unsigned i = 0; i < modifyCount; ++i) if (ch.paramLSB == numbers[i]) {
            ch.modify[i] = int(value) - 64;
            update(part);
            break;
        }
    } else if (ch.drum && ch.paramMSB >= 0x14 && ch.paramMSB <= 0x1f) {
        if (mode(part) == NEIRO_XG && ch.rhythm < 2) return; // Only DrumS1..4 are editable.
        if (mode(part) != NEIRO_XG && (ch.paramMSB < 0x18 || ch.paramMSB == 0x19)) return;
        constexpr uint8_t parameters[] = {11, 12, 13, 14, 0, 1, 2, 255, 4, 5, 6, 7};
        unsigned parameter = parameters[ch.paramMSB - 0x14];
        // Both protocols use pan 0 for a new position on every strike.
        drumParameter(*ch.drum, ch.paramLSB, parameter, value);
    }
}

// IDs 0..15 are the XG drum offsets. GS DT1 and NRPN share this path.
void NeiroSynth::drumParameter(DrumSetup &setup, unsigned note, unsigned id, unsigned value) {
    auto &key = setup.keys[note];
    int offset = int(value) - 64;
    switch (id) {
        case 0: key.coarse = offset; break;
        case 1: key.fine = offset; break;
        case 2: key.level = value; break;
        case 3: key.group = value; break;
        case 4: key.pan = value; break;
        case 5: key.reverb = value; break;
        case 6: key.chorus = value; break;
        case 7: key.delay = value; break;
        case 8: if (value < 2) key.single = !value; break;
        case 9: if (value < 2) key.noteOff = value; break;
        case 10: if (value < 2) key.noteOn = value; break;
        case 11: key.cutoff = offset; break;
        case 12: key.resonance = offset; break;
        case 13: key.attack = offset; break;
        case 14: key.decay = offset; break;
        case 15: key.release = offset; break;
        case 16: key.coarse = int(value) - int(note); break; // GS play note
        default: return;
    }
    for (auto &v : voices) {
        if (!v.region || v.key != int(note) || !v.percussion) continue;
        auto &ch = channels[v.channel];
        if (ch.drum == &setup && ch.preset == v.preset) {
            v.drumKey = key;
            v.update(ch, rate, false);
        }
    }
}
