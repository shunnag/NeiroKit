// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include <limits>

using namespace neiro;

Voice *VoicePool::allocate(unsigned part, const Preset *tone, const Region &r, uint64_t serial, double rate) {
    // Exclusive class needs a complete scan even with free slots.
    if (!r.gen[exclusiveClass]) {
        while (occupiedPrefix < limit && slots[occupiedPrefix].region) ++occupiedPrefix;
        if (occupiedPrefix < slots.size()) return &slots[occupiedPrefix];
    }
    Voice *candidate = nullptr;
    for (auto &v : slots) {
        if (!v.region) {
            candidate = &v;
            continue;
        }
        if (r.gen[exclusiveClass] && v.note != serial && v.channel == int(part) &&
            v.preset == tone && v.region->gen[exclusiveClass] == r.gen[exclusiveClass]) {
            v.pressed = v.sostenuto = false;
            v.volume.finish(int(rate * 0.005));
        }
        if (candidate && !candidate->region) continue;
        // Prefer a fading note and otherwise the oldest. Keep the layers
        // just allocated for this note until all older voices are gone.
        if (!candidate || (v.releasing() && !candidate->releasing()) ||
            (v.releasing() == candidate->releasing() && v.note < candidate->note)) candidate = &v;
    }
    return candidate;
}

void NeiroSynth::noteOn(unsigned part, int key, int velocity) {
    auto &ch = channels[part];
    if (!ch.preset || key < ch.lowKey || key > ch.highKey ||
        velocity < ch.lowVelocity || velocity > ch.highVelocity) return;
    const auto *drum = ch.drum ? &ch.drum->keys[key] : nullptr;
    if (drum && !drum->noteOn) return;
    // Match Note Off to the original key when a kit uses another sample key.
    int sampleKey = key;
    const Preset *tone = ch.preset;
    if (drum && mode(part) == NEIRO_MT32 && ch.selection.resolution != NEIRO_DIRECT) {
        tone = mt32Rhythm(ch, sampleKey);
        if (!tone) return;
    }
    if (ch.velocityDepth != 64 || ch.velocityOffset != 64)
        velocity = std::clamp(velocity * ch.velocityDepth / 64 + 2 * (ch.velocityOffset - 64), 1, 127);
    bool mono = ch.mono && !(drum && mode(part) == NEIRO_XG);
    bool single = ch.assignment == Assignment::single ||
        (ch.assignment == Assignment::instrument && drum && drum->single);
    if (mono || single || (drum && drum->group)) {
        for (auto &v : voices) {
            if (!v.region || v.channel != int(part)) continue;
            if (mono || (single && v.key == key) ||
                (drum && drum->group && v.drumKey.group == drum->group)) {
                v.pressed = v.sostenuto = false;
                v.volume.finish(int(rate * 0.005));
            }
        }
    }
    uint64_t serial = ++noteSerial;
    tone->play(sampleKey, velocity, [&](const Region &r) {
        Voice *candidate = voices.allocate(part, tone, r, serial, rate);
        if (!candidate || (candidate->region && candidate->note == serial)) return false;
        candidate->start(ch, *tone, r, part, key, sampleKey, velocity, serial, rate);
        voices.include(candidate);
        return true;
    });
    ch.lastKey = key;
    ch.portamentoSource = -1;
}

void NeiroSynth::noteOff(unsigned part, int key) {
    // One Note Off releases all layers of the oldest still-depressed Note On.
    uint64_t first = std::numeric_limits<uint64_t>::max();
    for (auto &v : voices)
        if (v.region && v.channel == int(part) && v.key == key && v.pressed && v.drumKey.noteOff) first = std::min(first, v.note);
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

void NeiroSynth::update(unsigned part, ControlChanges *changes, uint8_t fields) {
    if (changes) {
        changes->pending |= uint32_t(1) << part;
        changes->fields[part] |= fields;
        return;
    }
    for (auto &v : voices)
        if (v.region && v.channel == int(part)) v.update(channels[part], rate, false, fields);
}

void NeiroSynth::controllers(unsigned part, unsigned cc, unsigned value, ControlChanges *changes) {
    auto &ch = channels[part];
    auto old = ch.cc[cc];
    ch.cc[cc] = value;
    switch (cc) {
        case 0: case 32: return; // Latched by the next Program Change.
        case 1: return update(part, changes, ControlChanges::vibrato);
        case 7: case 11: return update(part, changes, ControlChanges::level);
        case 64: case 66:
            for (auto &v : voices) {
                if (!v.region || v.channel != int(part)) continue;
                if (cc == 66 && old < 64 && value >= 64 && v.pressed) v.sostenuto = true;
                if (cc == 66 && value < 64) v.sostenuto = false;
                if (!v.pressed && !v.sostenuto && ch.cc[64] < 64) v.off();
            }
            break;
        case 5: case 65: return;
        case 84: ch.portamentoSource = value; return;
        case 98: case 99: case 100: case 101: {
            bool nrpn = cc < 100;
            if (ch.nrpn != nrpn) ch.paramMSB = ch.paramLSB = 127;
            ch.nrpn = nrpn;
            if (cc & 1) ch.paramMSB = value;
            else ch.paramLSB = value;
            return;
        }
        case 6: case 38: case 96: case 97: dataEntry(part, cc, value); return;
        case 10: ch.randomPan = false; break;
        case 71: case 72: case 73: case 74:
            if (mode(part) == NEIRO_XG) {
                constexpr Modify targets[] = {resonance, releaseTime, attackTime, brightness};
                ch.modify[targets[cc - 71]] = int(value) - 64;
            }
            break;
        case 120:
            for (auto &v : voices) if (v.channel == int(part)) v.region = nullptr;
            voices.trim();
            if (std::none_of(voices.begin(), voices.end(), [&](const Voice &v) {
                return v.region && bus(v.channel) == bus(part);
            })) modules[bus(part)].effects.clear();
            return;
        case 121: {
            Channel reset;
            for (int i : {0, 7, 10, 32, 71, 72, 73, 74, 91, 93, 94}) reset.cc[i] = ch.cc[i];
            ch.cc = reset.cc;
            ch.paramMSB = ch.paramLSB = 127;
            ch.nrpn = false;
            ch.portamentoSource = -1;
            ch.pressure.fill(0);
            ch.aftertouch = 0;
            ch.bend = 8192;
            for (auto &v : voices) if (v.region && v.channel == int(part)) {
                v.sostenuto = false;
                if (!v.pressed) v.off();
            }
            break;
        }
        case 123: case 124: case 125: case 126: case 127:
            if (cc >= 126) ch.mono = cc == 126;
            release(part, false);
            return;
        default: break;
    }
    update(part, changes);
}

namespace {
bool allowed(const Channel &ch, unsigned cc) {
    if (cc >= 120) return true;
    if (!ch.receive[controlChange]) return false;
    switch (cc) {
        case 0: return ch.receive[bankSelect];
        case 32: return ch.receive[bankSelect] && ch.receive[bankLSB];
        case 1: return ch.receive[modWheel];
        case 5: case 65: case 84: return ch.receive[portamento];
        case 7: return ch.receive[volumeCC];
        case 10: return ch.receive[panCC];
        case 11: return ch.receive[expressionCC];
        case 64: return ch.receive[holdPedal];
        case 66: return ch.receive[sostenutoPedal];
        case 67: return ch.receive[softPedal];
        case 98: case 99: return ch.receive[nonRegistered];
        case 100: case 101: return ch.receive[registered];
        default: return true;
    }
}
} // namespace

void NeiroSynth::message(unsigned port, uint8_t status, uint8_t a, uint8_t b, ControlChanges *changes) {
    const unsigned input = (port << 4) | (status & 15);
    for (unsigned part = 0; part < channels.size(); ++part) {
        auto &ch = channels[part];
        if (ch.input != input) continue;
        switch (status & 0xf0) {
            case 0x80: case 0x90:
                if (!ch.receive[notes]) break;
                if ((status & 0x10) && b) noteOn(part, a, b);
                else noteOff(part, a);
                break;
            case 0xa0:
                if (mode(part) == NEIRO_XG && ch.drum) break;
                if (ch.receive[polyPressure]) { ch.pressure[a] = b; update(part, changes); }
                break;
            case 0xb0:
                if (!allowed(ch, a)) break;
                if (mode(part) == NEIRO_MT32 && a < 120 && a != 1 && a != 6 && a != 7 &&
                    a != 10 && a != 11 && a != 64 && a != 100 && a != 101) break;
                if (mode(part) == NEIRO_XG && ch.drum && (a == 67 || a == 84)) break;
                if ((a == 0 || a == 32) && mode(part) == NEIRO_XG && part % 16 == 9 && ch.rhythm) break;
                controllers(part, a, b, changes);
                break;
            case 0xc0: if (ch.receive[programChange]) choose(part, a); break;
            case 0xd0:
                if (ch.receive[channelPressure]) { ch.aftertouch = a; update(part, changes, ControlChanges::vibrato); }
                break;
            case 0xe0:
                if (ch.receive[pitch]) { ch.bend = a | (b << 7); update(part, changes, ControlChanges::pitch); }
                break;
        }
    }
}

void NeiroSynth::write(unsigned port, uint8_t byte) {
    auto &stream = streams[port];
    if (byte >= 0xf8) {
        if (byte == 0xff) reset();
        return; // Real-time messages can occur within channel messages and SysEx.
    }
    if (byte & 0x80) {
        if (byte == 0xf7 && stream.exclusive && !stream.overflow) systemExclusive(port);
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
            message(port, stream.running, single ? byte : stream.first, single ? 0 : byte);
            stream.pending = false;
        } else {
            stream.first = byte;
            stream.pending = true;
        }
    }
}
