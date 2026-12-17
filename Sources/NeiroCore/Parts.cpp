// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include "Diagnostic.hpp"

using namespace neiro;

NeiroSynth::NeiroSynth(const NeiroBank &source, double sampleRate, unsigned polyphony)
    : bank(source.data), mapping(*bank), rate(sampleRate),
      modules{Module(rate), Module(rate)}, voices(polyphony) {
    for (auto &voice : voices) voice.resampler.prepare();
    reset();
}

void Module::reset(uint8_t newProfile, bool dual) {
    profile = newProfile;
    master = attenuation = 1;
    pan = tuning = 0;
    transpose = 0;
    effects.reset(profile, dual);
}

uint8_t NeiroSynth::gsProfile() const {
    return preferred >= NEIRO_SC55 && preferred <= NEIRO_SC88_PRO ? preferred : uint8_t(NEIRO_SC88_PRO);
}

void NeiroSynth::reset() {
    streams = {};
    dual = false;
    initialize(0, preferred, false);
}

void NeiroSynth::initialize(unsigned port, uint8_t profile, bool keepDefaults) {
    const unsigned start = dual ? port * 16 : 0, end = dual ? start + 16 : 32;
    if (!dual) noteSerial = 0;
    modules[dual ? port : 0].reset(profile, dual);
    for (auto &v : voices)
        if (v.channel >= int(start) && v.channel < int(end)) v.region = nullptr;
    for (unsigned i = start / 8; i < end / 8; ++i) sharedDrums[i] = DrumSetup{};
    for (unsigned i = start; i < end; ++i) {
        auto &ch = channels[i];
        auto zero = ch.mapZero;
        ch = Channel{};
        ch.mapZero = keepDefaults ? zero :
            (preferred == NEIRO_SC55_MAP ? 1 : preferred == NEIRO_SC88 ? 2 : 3);
        ch.input = i;
        ch.rhythm = i % 16 == 9;
        if (profile == NEIRO_GM) {
            ch.receive[bankSelect] = false;
            ch.receive[nonRegistered] = false;
        } else if (profile != NEIRO_AUTO) {
            ch.cc[91] = 40;
            if (profile == NEIRO_XG) {
                // MU80 Multi mode starts A10 on DrumS1 and B10 on DrumS3.
                ch.assignment = Assignment::single;
                if (ch.rhythm) {
                    ch.cc[0] = 127;
                    ch.rhythm = i < 16 ? 2 : 4;
                    ch.assignment = Assignment::instrument;
                }
            }
        }
        localDrums[i] = DrumSetup{};
    }
    for (unsigned i = start; i < end; ++i) {
        if (profile == NEIRO_MT32) initMT32(i);
        else choose(i, 0);
    }
}

void NeiroSynth::setInput(unsigned part, unsigned input) {
    auto &ch = channels[part];
    if (ch.input == input) return;
    release(part, true); // Its old sender can no longer reach this part.
    ch.input = input;
}

void NeiroSynth::tune(unsigned port) {
    auto &m = modules[dual ? port : 0];
    for (unsigned i = 0; i < channels.size(); ++i) {
        if (&modules[bus(i)] != &m) continue;
        channels[i].masterCents = m.tuning + 100.f * m.transpose;
        update(i);
    }
}

void NeiroSynth::choose(unsigned part, unsigned program) {
    auto &ch = channels[part];
    const uint8_t profile = mode(part);
    uint8_t map = profile;
    uint8_t msb = ch.cc[0], lsb = ch.cc[32];
    uint8_t kind = ch.rhythm ? NEIRO_DRUM : NEIRO_MELODIC;
    if (profile == NEIRO_XG) {
        // Drum kits, sound effects and melodic variations have independent
        // namespaces. A bank change alone does not publish a new choice.
        switch (msb) {
            case 0: kind = NEIRO_MELODIC; break;
            case 126: kind = NEIRO_SFX_KIT; break;
            case 127: kind = NEIRO_DRUM; break;
            default: kind = NEIRO_SFX; break;
        }
    } else if ((profile >= NEIRO_SC55_MAP && profile <= NEIRO_SC88_PRO) ||
               (profile == NEIRO_AUTO && lsb >= 1 && lsb <= 3)) {
        auto number = lsb >= 1 && lsb <= 3 ? lsb : ch.mapZero;
        map = number == 1 ? NEIRO_SC55_MAP : number == 2 ? NEIRO_SC88 : NEIRO_SC88_PRO;
    }
    Request request{map, kind, msb, lsb, uint8_t(program)};
    Choice choice = mapping.resolve(request, ch.lastLSB);
    ToneAddress address{ToneAddress::midi, request, ch.lastLSB};
    auto &s = ch.selection;
    s = {map, kind, msb, lsb, uint8_t(program), choice.resolution, 0, 0, 0, choice.reason};

    // A missing kit keeps the last playable kit, even after melodic playback.
    if (choice.resolution == NEIRO_RETAINED && kind == NEIRO_DRUM &&
        (!ch.drum || ch.preset != ch.lastKit || !ch.lastKit)) {
        if (ch.lastKit) {
            choice.preset = ch.lastKit;
            address = ch.kitTone;
        } else {
            request.program = 0;
            address.request = request;
            choice = mapping.resolve(request, ch.lastLSB);
            s.resolution = choice.preset ? NEIRO_FALLBACK : NEIRO_SILENT;
        }
        program = ch.kitProgram;
    } else if (choice.resolution == NEIRO_RETAINED) return;

    ch.preset = choice.preset;
    ch.tone = address;
    ch.program = program;
    if (kind == NEIRO_MELODIC && profile == NEIRO_XG && choice.preset) ch.lastLSB = choice.variation;
    ch.drum = nullptr;
    if (kind == NEIRO_DRUM || kind == NEIRO_SFX_KIT) {
        if (kind == NEIRO_DRUM && choice.preset) {
            ch.lastKit = choice.preset;
            ch.kitTone = address;
            ch.kitProgram = program;
        }
        if (profile == NEIRO_XG) {
            if (!ch.rhythm) ch.rhythm = 1;
            ch.drum = ch.rhythm >= 2 ? &sharedDrums[ch.rhythm - 2] : &localDrums[part];
        } else {
            ch.drum = &sharedDrums[(part / 16) * 2 + (ch.rhythm - 1)];
        }
        if (ch.drum->preset != ch.preset) {
            // A setup can already contain edits before its first assignment.
            if (ch.drum->preset) *ch.drum = DrumSetup{};
            ch.drum->preset = ch.preset;
        }
        ch.drum->tone = ch.preset ? address : ToneAddress{};
        if (profile != NEIRO_XG) {
            for (auto &other : channels) {
                if (&other == &ch || other.drum != ch.drum) continue;
                other.preset = other.lastKit = ch.preset;
                other.tone = address;
                other.kitTone = ch.drum->tone;
                other.program = other.kitProgram = program;
                other.selection = s;
            }
        }
    } else if (profile == NEIRO_XG) ch.rhythm = 0;
}

void NeiroSynth::setRhythm(unsigned part, unsigned rhythm) {
    auto &ch = channels[part];
    if (mode(part) == NEIRO_XG) {
        if (rhythm > 5) return;
        if (rhythm >= 2) {
            for (const auto &other : channels) {
                if (other.drum == &sharedDrums[rhythm - 2] && other.lastKit) {
                    ch.kitProgram = other.kitProgram;
                    break;
                }
            }
        }
        ch.rhythm = rhythm;
        ch.cc[0] = rhythm ? 127 : 0;
        ch.cc[32] = 0;
        choose(part, rhythm ? ch.kitProgram : 0);
        return;
    }
    if (rhythm > 2 || ch.rhythm == rhythm) return;
    ch.rhythm = rhythm;
    ch.cc[0] = 0;
    if (rhythm) {
        auto target = &sharedDrums[(part / 16) * 2 + rhythm - 1];
        for (const auto &other : channels) {
            if (other.drum != target) continue;
            ch.drum = target;
            ch.preset = ch.lastKit = other.preset;
            ch.tone = other.tone;
            ch.kitTone = other.preset ? other.tone : ToneAddress{};
            ch.program = ch.kitProgram = other.program;
            ch.selection = other.selection;
            return;
        }
    }
    ch.drum = nullptr;
    choose(part, 0);
}

int neiro_synth_configure(NeiroSynth *s, unsigned profile, unsigned device,
                          const NeiroMappingRule *rules, size_t count) {
    return neiro_synth_configure_ex(s, profile, device, rules, count, nullptr);
}

int neiro_synth_configure_ex(NeiroSynth *s, unsigned profile, unsigned device,
                             const NeiroMappingRule *rules, size_t count, NeiroErrorInfo *info) {
    return attempt(info, 0, [&] {
        if (!s) throw Failure{NEIRO_ERROR_ARGUMENT, "Missing synthesizer"};
        if (profile > NEIRO_MT32) throw Failure{NEIRO_ERROR_PROFILE, "Unknown MIDI profile"};
        if (device > 15) throw Failure{NEIRO_ERROR_DEVICE, "Expected a device number from 0 to 15"};
        s->mapping.configure(rules, count);
        s->preferred = profile;
        s->device = device;
        s->reset();
        return 1;
    });
}

int neiro_synth_selection(const NeiroSynth *s, unsigned part, NeiroSelection *out) {
    if (!s || !out || part >= s->channels.size()) return 0;
    const Channel &ch = s->channels[part];
    *out = ch.selection;
    if (ch.preset) {
        out->bank = ch.preset->bank;
        out->preset = ch.preset->program;
        out->has_preset = 1;
    }
    return 1;
}

int neiro_synth_select(NeiroSynth *s, unsigned part, unsigned bank, unsigned program) {
    if (!s || part >= s->channels.size()) return 0;
    auto p = s->bank->find(bank, program);
    if (!p) return 0;
    auto &ch = s->channels[part];
    bool xg = s->mode(part) == NEIRO_XG;
    ch.preset = p;
    ch.tone = {ToneAddress::direct, {}, 0, p->bank, p->program};
    ch.program = program;
    ch.rhythm = bank == 128;
    ch.drum = ch.rhythm ? &s->localDrums[part] : nullptr;
    if (ch.drum) *ch.drum = DrumSetup{};
    ch.cc[0] = xg && ch.rhythm ? 127 : (bank < 128 && !xg ? bank : 0);
    ch.cc[32] = bank < 128 && xg ? bank : 0;
    ch.selection = {s->mode(part), uint8_t(ch.rhythm ? NEIRO_DRUM : NEIRO_MELODIC),
                    ch.cc[0], ch.cc[32], uint8_t(program), NEIRO_DIRECT, 0, 0, 0, 0};
    return 1;
}
