// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include <limits>

using namespace neiro;

NeiroSynth::NeiroSynth(const NeiroBank &source, double sampleRate, unsigned polyphony)
    : bank(source.data), rate(sampleRate), voices(polyphony), effects(rate) {
    Resampler::prepare();
    reset();
}

void NeiroSynth::reset() {
    stream = {};
    master = 1;
    xg = false;
    noteSerial = 0;
    for (auto &v : voices) v.region = nullptr;
    effects.clear();
    for (unsigned i = 0; i < channels.size(); ++i) {
        channels[i] = Channel{};
        channels[i].drums = i == 9;
        choose(i, 0);
    }
}

void NeiroSynth::choose(unsigned part, unsigned program) {
    auto &ch = channels[part];
    ch.program = program;
    unsigned msb = ch.cc[0], lsb = ch.cc[32];
    bool drums = ch.drums || (xg && msb == 127);
    if (drums) {
        ch.preset = bank->find(128, program);
        if (!ch.preset) ch.preset = bank->find(128, 0);
        return;
    }
    // GS variations normally live in MSB. XG voices normally use LSB.
    unsigned number = xg ? lsb : msb;
    ch.preset = bank->find(number, program);
    if (!ch.preset && !xg && !msb && lsb) ch.preset = bank->find(lsb, program);
    if (!ch.preset) ch.preset = bank->find(0, program);
    if (!ch.preset) ch.preset = bank->find(0, 0);
    if (!ch.preset) ch.preset = &bank->presets.front();
}

void NeiroSynth::noteOn(unsigned part, int key, int velocity) {
    const auto &ch = channels[part];
    if (!ch.preset) return;
    uint64_t serial = ++noteSerial;
    for (const auto &r : ch.preset->regions) {
        if (key < r.lowKey || key > r.highKey || velocity < r.lowVelocity || velocity > r.highVelocity) continue;
        Voice *candidate = nullptr;
        for (auto &v : voices) {
            if (!v.region) {
                candidate = &v;
                if (!r.gen[exclusiveClass]) break;
                continue;
            }
            if (r.gen[exclusiveClass] && v.note != serial && v.channel == int(part) &&
                v.preset == ch.preset && v.region->gen[exclusiveClass] == r.gen[exclusiveClass]) {
                v.pressed = v.sostenuto = false;
                v.volume.finish(int(rate * 0.005));
            }
            if (candidate && !candidate->region) continue;
            // Prefer a fading note and otherwise the oldest. Keep the layers
            // just allocated for this note until all older voices are gone.
            if (!candidate || (v.releasing() && !candidate->releasing()) ||
                (v.releasing() == candidate->releasing() && v.note < candidate->note)) candidate = &v;
        }
        if (!candidate || (candidate->region && candidate->note == serial)) break;
        candidate->start(ch, r, part, key, velocity, serial, rate);
    }
}

void NeiroSynth::noteOff(unsigned part, int key) {
    // One Note Off releases all layers of the oldest still-depressed Note On.
    uint64_t first = std::numeric_limits<uint64_t>::max();
    for (auto &v : voices)
        if (v.region && v.channel == int(part) && v.key == key && v.pressed) first = std::min(first, v.note);
    for (auto &v : voices) {
        if (v.region && v.note == first && v.channel == int(part) && v.key == key) {
            v.pressed = false;
            if (!v.sostenuto && channels[part].cc[64] < 64) v.off();
        }
    }
}

void NeiroSynth::release(unsigned part, bool ignorePedals) {
    for (auto &v : voices) {
        if (!v.region || v.channel != int(part)) continue;
        v.pressed = false;
        if (ignorePedals) v.sostenuto = false;
        if (ignorePedals || (!v.sostenuto && channels[part].cc[64] < 64)) v.off();
    }
}

void NeiroSynth::update(unsigned part) {
    for (auto &v : voices)
        if (v.region && v.channel == int(part)) v.update(channels[part], rate, false);
}

void NeiroSynth::controllers(unsigned part, unsigned cc, unsigned value) {
    auto &ch = channels[part];
    auto old = ch.cc[cc];
    ch.cc[cc] = value;
    switch (cc) {
        case 0: case 32: return; // Latched by the next Program Change.
        case 64: case 66:
            for (auto &v : voices) {
                if (!v.region || v.channel != int(part)) continue;
                if (cc == 66 && old < 64 && value >= 64 && v.pressed) v.sostenuto = true;
                if (cc == 66 && value < 64) v.sostenuto = false;
                if (!v.pressed && !v.sostenuto && ch.cc[64] < 64) v.off();
            }
            break;
        case 98: case 99: ch.rpnMSB = ch.rpnLSB = 127; return;
        case 100: ch.rpnLSB = value; return;
        case 101: ch.rpnMSB = value; return;
        case 6: case 38:
            if (ch.rpnMSB) return;
            switch (ch.rpnLSB) {
                case 0:
                    if (cc == 6) ch.bendSemitones = value;
                    else ch.bendCents = std::min(value, 99u);
                    break;
                case 1: ch.fine = cc == 6 ? (value << 7) | (ch.fine & 127) : (ch.fine & ~127) | value; break;
                case 2: if (cc == 6) ch.coarse = value; break;
                default: return;
            }
            break;
        case 120:
            for (auto &v : voices) if (v.channel == int(part)) v.region = nullptr;
            if (!neiro_synth_active_voices(this)) effects.clear();
            return;
        case 121: {
            Channel reset;
            for (int i : {0, 7, 10, 32, 91, 93}) reset.cc[i] = ch.cc[i];
            ch.cc = reset.cc;
            ch.rpnMSB = ch.rpnLSB = 127;
            ch.pressure.fill(0);
            ch.aftertouch = 0;
            ch.bend = 8192;
            for (auto &v : voices) if (v.region && v.channel == int(part)) {
                v.sostenuto = false;
                if (!v.pressed) v.off();
            }
            break;
        }
        case 123: case 124: case 125: case 126: case 127: release(part, false); return;
        default: break;
    }
    update(part);
}

void NeiroSynth::message(uint8_t status, uint8_t a, uint8_t b) {
    const unsigned part = status & 15;
    auto &ch = channels[part];
    switch (status & 0xf0) {
        case 0x80: noteOff(part, a); break;
        case 0x90: if (b) noteOn(part, a, b); else noteOff(part, a); break;
        case 0xa0: ch.pressure[a] = b; update(part); break;
        case 0xb0: controllers(part, a, b); break;
        case 0xc0: choose(part, a); break;
        case 0xd0: ch.aftertouch = a; update(part); break;
        case 0xe0: ch.bend = (b << 7) | a; update(part); break;
    }
}

void NeiroSynth::systemExclusive() {
    const auto &s = stream.sysex;
    size_t n = stream.length;
    if (n == 4 && s[0] == 0x7e && s[2] == 9 && (s[3] == 1 || s[3] == 3)) {
        reset(); // GM1/GM2 System On
    } else if (n == 6 && s[0] == 0x7f && s[2] == 4 && s[3] == 1) {
        master = float((s[5] << 7) | s[4]) / 16383;
    } else if (n == 7 && s[0] == 0x43 && (s[1] & 0x70) == 0x10 && s[2] == 0x4c &&
               s[3] == 0 && s[4] == 0 && s[5] == 0x7e && s[6] == 0) {
        reset();
        xg = true;
    } else if (n == 9 && s[0] == 0x41 && s[2] == 0x42 && s[3] == 0x12 &&
               ((s[4] + s[5] + s[6] + s[7] + s[8]) & 127) == 0 && s[4] == 0x40) {
        if (s[5] == 0 && s[6] == 0x7f && s[7] == 0) reset(); // GS Reset
        else if (s[5] == 0 && s[6] == 4) master = s[7] / 127.f;
        else if ((s[5] & 0xf0) == 0x10 && s[6] == 0x15) {
            unsigned p = s[5] & 15;
            unsigned part = p == 0 ? 9 : (p <= 9 ? p - 1 : p);
            channels[part].drums = s[7] != 0;
            choose(part, channels[part].program);
        }
    }
}

void NeiroSynth::write(uint8_t byte) {
    if (byte >= 0xf8) {
        if (byte == 0xff) reset();
        return; // Real-time messages can occur within channel messages and SysEx.
    }
    if (byte & 0x80) {
        if (byte == 0xf7 && stream.exclusive && !stream.overflow) systemExclusive();
        stream.running = byte < 0xf0 ? byte : 0;
        stream.exclusive = byte == 0xf0;
        stream.pending = stream.overflow = false;
        stream.length = 0;
        return;
    }
    if (stream.exclusive) {
        if (stream.length < stream.sysex.size()) stream.sysex[stream.length++] = byte;
        else stream.overflow = true;
    } else if (stream.running) {
        bool single = (stream.running & 0xe0) == 0xc0;
        if (single || stream.pending) {
            message(stream.running, single ? byte : stream.first, single ? 0 : byte);
            stream.pending = false;
        } else {
            stream.first = byte;
            stream.pending = true;
        }
    }
}
