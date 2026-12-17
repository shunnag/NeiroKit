// SPDX-License-Identifier: MIT
#include "Synth.hpp"

using namespace neiro;

namespace {
unsigned blockPart(unsigned block) {
    // In GS, block zero is the tenth part. Blocks 1..9 precede it.
    return block == 0 ? 9 : block <= 9 ? block - 1 : block;
}

int nibbles(const uint8_t *data, size_t size) {
    int n = 0;
    for (size_t i = 0; i < size; ++i) {
        if (data[i] > 15) return -1;
        n = (n << 4) | data[i];
    }
    return n;
}

void receiveSwitch(Channel &ch, unsigned index, unsigned value) {
    if (index < receiveCount && value <= 1) ch.receive.set(index, value);
}
} // namespace

void NeiroSynth::systemExclusive(unsigned port) {
    const auto &s = streams[port].sysex;
    size_t n = streams[port].length;
    if (n < 4) return;
    unsigned id = 0x10 + device;
    if ((s[0] == 0x7e || s[0] == 0x7f) && (s[1] == 0x7f || s[1] == id)) {
        if (s[0] == 0x7e && n == 4 && s[2] == 9 && (s[3] == 1 || s[3] == 3))
            initialize(port, s[3] == 1 ? NEIRO_GM : NEIRO_AUTO, true);
        else if (s[0] == 0x7f && n == 6 && s[2] == 4 && s[3] == 1)
            modules[dual ? port : 0].master = float((s[5] << 7) | s[4]) / 16383;
        return;
    }
    if (s[1] != id) return;
    if (s[0] == 0x41 && (s[2] == 0x42 || s[2] == 0x16) && s[3] == 0x12 &&
        n >= 9 && n <= (s[2] == 0x42 ? 136u : 264u)) {
        // Check address, payload and checksum before changing any state.
        unsigned sum = 0;
        for (size_t i = 4; i < n; ++i) sum += s[i];
        if (sum & 127) return;
        if (s[2] == 0x16) mt32Message(port, s[4], s[5], s[6], s.data() + 7, n - 8);
        else gsMessage(port, s[4], s[5], s[6], s.data() + 7, n - 8);
    } else if (s[0] == 0x43 && s[2] == 0x4c && n >= 7) {
        xgMessage(port, s[3], s[4], s[5], s.data() + 6, n - 6);
    }
}

void NeiroSynth::gsMessage(unsigned port, unsigned high, unsigned mid, unsigned low,
                           const uint8_t *data, size_t length) {
    uint8_t value = data[0];
    if (high == 0) {
        if (length != 1 || value > 1) return;
        if (mid == 0 && low == 0x7f) {
            dual = value;
            initialize(0, gsProfile(), true);
            if (dual) initialize(1, gsProfile(), true);
        } else if (mid == 1 && low < 32 && mode(low) != NEIRO_MT32) {
            unsigned part = (low & 16) + blockPart(low & 15);
            setInput(part, (channels[part].input & ~16u) | (value << 4));
        }
        return;
    }
    // 40/41 address the receiving port, 50/51 the opposite group.
    if (high == 0x50 || high == 0x51) { port ^= 1; high -= 0x10; }
    if (high != 0x40 && high != 0x41) return;
    auto &module = modules[dual ? port : 0];
    if (high == 0x40 && mid == 0 && low == 0x7f && length == 1 && !value) {
        initialize(port, gsProfile(), true);
        return;
    }
    if (module.profile == NEIRO_XG || module.profile == NEIRO_MT32) return;
    if (high == 0x41) {
        if (mid >= 0x20 || length != 1) return;
        constexpr unsigned offsets[] = {255, 16, 2, 3, 4, 5, 6, 9, 10, 7};
        if ((mid & 15) < std::size(offsets))
            drumParameter(sharedDrums[port * 2 + (mid >> 4)], low, offsets[mid & 15], value);
        return;
    }
    if (mid == 0) {
        if (low == 0 && length == 4) {
            int n = nibbles(data, 4);
            if (n >= 24 && n <= 2024) { module.tuning = (n - 1024) * 0.1f; tune(port); }
        } else if (length == 1) {
            if (low == 4) module.master = value / 127.f;
            if (low == 5 && value >= 40 && value <= 88) { module.transpose = value - 64; tune(port); }
            if (low == 6 && value) module.pan = (value - 64) / 63.f;
        }
        return;
    }
    if (mid == 1 && length == 1) {
        if (!dual || low < 0x40) module.effects.gsParameter(low, value);
        return;
    }
    unsigned part = port * 16 + blockPart(mid & 15);
    auto &ch = channels[part];
    if ((mid >> 4) == 4 && length == 1) {
        if (low == 0 && value <= 3) {
            ch.cc[32] = value;
            choose(part, ch.program);
        } else if (low == 1 && value && value <= 3) {
            ch.mapZero = value;
            if (!ch.cc[32]) choose(part, ch.program);
        }
        return;
    }
    if ((mid >> 4) != 1) return;
    if (low == 0 && length == 2) {
        ch.cc[0] = value;
        choose(part, data[1]);
        return;
    }
    if (low == 0x17 && length == 2) {
        int n = nibbles(data, 2);
        if (n < 8 || n > 248) return;
        ch.detuneHz = (n - 128) * 0.1f;
    } else if (low == 0x2a && length == 2) {
        ch.fine = value * 128 + data[1];
    } else if (low == 0x40 && length == 12) {
        for (size_t i = 0; i < 12; ++i) ch.scale[i] = data[i] - 64;
    } else if (length == 1) {
        if (low >= 3 && low <= 0x12) {
            receiveSwitch(ch, low - 3, value);
            return;
        }
        switch (low) {
            case 0x02:
                if (value <= 16) setInput(part, (ch.input & 16) | (value == 16 ? 64 : value));
                return;
            case 0x13: if (value <= 1) ch.mono = !value; return;
            case 0x14:
                if (value <= 2) ch.assignment = value ? Assignment::multi : Assignment::single;
                return;
            case 0x15: setRhythm(part, value); return;
            case 0x16: if (value >= 40 && value <= 88) ch.shift = value - 64; break;
            case 0x19: ch.cc[7] = value; break;
            case 0x1a: ch.velocityDepth = value; return;
            case 0x1b: ch.velocityOffset = value; return;
            case 0x1c: ch.randomPan = !value; ch.cc[10] = value ? value : 64; break;
            case 0x1d: ch.lowKey = value; return;
            case 0x1e: ch.highKey = value; return;
            case 0x21: ch.cc[93] = value; break;
            case 0x22: ch.cc[91] = value; break;
            case 0x23: receiveSwitch(ch, bankSelect, value); return;
            case 0x24:
                receiveSwitch(ch, bankLSB, value);
                if (!value) ch.cc[32] = 0;
                return;
            case 0x2c: if (!dual) ch.cc[94] = value; break;
            default: {
                if (low < 0x30 || low > 0x37) return;
                constexpr Modify ids[] = {vibratoRate, vibratoDepth, brightness, resonance,
                                          attackTime, decayTime, releaseTime, vibratoDelay};
                ch.modify[ids[low - 0x30]] = value - 64;
            }
        }
    } else return;
    update(part);
}

void NeiroSynth::xgMessage(unsigned port, unsigned high, unsigned mid, unsigned low,
                           const uint8_t *data, size_t length) {
    uint8_t value = data[0];
    if (!high && !mid && (low == 0x7e || low == 0x7f) && length == 1 && !value) {
        dual = false;
        initialize(port, NEIRO_XG, true);
        return;
    }
    auto &module = modules[0];
    if (module.profile != NEIRO_XG || dual) return;
    if (!high && !mid) {
        if (low == 0 && length == 4) {
            int n = nibbles(data, 4);
            if (n >= 0 && n <= 2047) { module.tuning = (n - 1024) * 0.1f; tune(port); }
        } else if (length == 1) {
            if (low == 4) module.master = value / 127.f;
            if (low == 5) module.attenuation = (127 - value) / 127.f;
            if (low == 6 && value >= 40 && value <= 88) { module.transpose = value - 64; tune(port); }
            if (low == 0x7d && value < 4) sharedDrums[value].keys = {};
        }
        return;
    }
    if (high == 2 && mid == 1) {
        bool pair = low == 0 || low == 0x20 || low == 0x40 || (low >= 0x42 && low <= 0x54 && !(low & 1));
        if (length == (pair ? 2 : 1))
            module.effects.xgParameter(low, pair ? value * 128 + data[1] : value);
        return;
    }
    if (high >= 0x30 && high <= 0x33 && length == 1 && low < 16) {
        drumParameter(sharedDrums[high & 3], mid, low, value);
        return;
    }
    if (high != 8 || mid >= 32) return;
    auto &ch = channels[mid];
    if (low == 9 && length == 2) {
        int n = nibbles(data, 2);
        if (n < 0) return;
        ch.detuneHz = (n - 128) * 0.1f;
    } else if (length == 1) {
        if (low >= 0x30 && low <= 0x40) {
            receiveSwitch(ch, low - 0x30, value);
            return;
        }
        switch (low) {
            case 1: ch.cc[0] = value; return;
            case 2: ch.cc[32] = value; return;
            case 3: choose(mid, value); return;
            case 4: if (value < 32 || value == 127) setInput(mid, value); return;
            case 5: if (value < 2) ch.mono = !value; return;
            case 6: if (value <= 2) ch.assignment = static_cast<Assignment>(value); return;
            case 7: setRhythm(mid, value); return;
            case 8: if (value >= 40 && value <= 88) ch.shift = value - 64; break;
            case 0x0b: ch.cc[7] = value; break;
            case 0x0c: ch.velocityDepth = value; return;
            case 0x0d: ch.velocityOffset = value; return;
            case 0x0e: ch.randomPan = !value; ch.cc[10] = value ? value : 64; break;
            case 0x0f: ch.lowKey = value; return;
            case 0x10: ch.highKey = value; return;
            case 0x11: ch.dry = value; break;
            case 0x12: ch.cc[93] = value; break;
            case 0x13: ch.cc[91] = value; break;
            case 0x14: ch.cc[94] = value; break;
            case 0x23: if (value >= 40 && value <= 88) ch.bendSemitones = value - 64; break;
            case 0x6d: ch.lowVelocity = value; return;
            case 0x6e: ch.highVelocity = value; return;
            default:
                if (low >= 0x15 && low <= 0x1c) ch.modify[low - 0x15] = value - 64;
                else if (low >= 0x41 && low <= 0x4c) ch.scale[low - 0x41] = value - 64;
                else return;
        }
    } else return;
    update(mid);
}
