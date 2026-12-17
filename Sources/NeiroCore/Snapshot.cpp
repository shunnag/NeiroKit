// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include <cstring>
#include <limits>

using namespace neiro;

namespace {
// Version 1. These are byte counts on disk, independent of C++ layout.
// Only change the schema with a new version and a matching decoder.
constexpr uint32_t version = 1;
constexpr uint32_t signature = 0x59534b4e; // "NKSY", little endian
constexpr size_t headerSize = 16;
constexpr size_t moduleSize = 156, streamSize = 1031, channelSize = 344;
constexpr size_t drumSize = 11 + 128 * 16;
constexpr size_t imageSize = headerSize + 5 + 2 * (moduleSize + streamSize)
                           + 32 * channelSize + 36 * drumSize;

uint32_t checksum(const uint8_t *p, size_t count) {
    // CRC-32/ISO-HDLC of the payload.
    static constexpr auto table = [] {
        std::array<uint32_t, 256> result{};
        for (uint32_t i = 0; i < result.size(); ++i) {
            uint32_t x = i;
            for (int j = 0; j < 8; ++j) x = (x >> 1) ^ (x & 1 ? 0xedb88320u : 0);
            result[i] = x;
        }
        return result;
    }();
    uint32_t x = 0xffffffff;
    for (size_t i = 0; i < count; ++i) x = (x >> 8) ^ table[(x ^ p[i]) & 255];
    return ~x;
}

struct Invalid {};

// One field list for both directions. The caller checks the entire buffer
// size first. Byte loads also work for unaligned slices of a host save file.
class Codec {
    const uint8_t *src;
    uint8_t *dst;
    size_t position = 0;

    uint32_t bits(uint32_t value, unsigned width) {
        if (position + width > imageSize) throw Invalid{};
        if (src) {
            value = 0;
            for (unsigned i = 0; i < width; ++i) value |= uint32_t(src[position++]) << (8 * i);
        } else {
            for (unsigned i = 0; i < width; ++i) dst[position++] = uint8_t(value >> (8 * i));
        }
        return value;
    }
public:
    explicit Codec(const uint8_t *input) : src(input), dst(nullptr) {}
    explicit Codec(uint8_t *output) : src(nullptr), dst(output) {}
    size_t offset() const { return position; }
    void require(bool condition) { if (!condition) throw Invalid{}; }

    template<class T> void byte(T &value, int low = 0, int high = 127) {
        int v = int(value);
        if (src) {
            v = int(bits(0, 1));
            if (low < 0 && v >= 128) v -= 256;
        }
        require(v >= low && v <= high);
        if (src) value = T(v);
        else bits(uint8_t(v), 1);
    }
    void flag(bool &value) { byte(value, 0, 1); }
    template<class T> void word(T &value, size_t limit = 65535) {
        uint32_t v = bits(uint32_t(value), 2);
        require(v <= limit);
        value = T(v);
    }
    void uint32(uint32_t &value) { value = bits(value, 4); }
    void number(float &value, float min = 0, float max = 1) {
        static_assert(sizeof(float) == 4 && std::numeric_limits<float>::is_iec559);
        uint32_t raw;
        std::memcpy(&raw, &value, sizeof(raw));
        uint32(raw);
        std::memcpy(&value, &raw, sizeof(value));
        require(value >= min && value <= max);
    }
    void header(uint32_t &crc) {
        uint32_t v = version, magic = signature, size = imageSize;
        uint32(v); uint32(magic); uint32(size); uint32(crc);
        require(v == version && magic == signature && size == imageSize);
    }
};

struct ModuleState {
    uint8_t profile = NEIRO_AUTO;
    float master = 1, attenuation = 1, pan = 0, tuning = 0;
    int transpose = 0;
    std::array<uint8_t, 3> mtReverb{0, 5, 3};
    Effects::Settings fx;
    VariationSettings variation;
};

void fields(Codec &c, ModuleState &m) {
    const auto start = c.offset();
    c.byte(m.profile, 0, NEIRO_MT32);
    c.number(m.master); c.number(m.attenuation);
    c.number(m.pan, -1, 1); c.number(m.tuning, -103, 103);
    c.byte(m.transpose, -24, 24);
    c.byte(m.mtReverb[0], 0, 3); c.byte(m.mtReverb[1], 0, 7); c.byte(m.mtReverb[2], 0, 7);
    c.require(m.profile == NEIRO_MT32 || m.mtReverb[0] == 0);

    auto &s = m.fx;
    c.number(s.roomLevel, 0, 2); c.number(s.chorusLevel, 0, 2); c.number(s.feedback, 0, 1.25f);
    c.number(s.chorusToRoom, 0, 2); c.number(s.chorusToDelay); c.number(s.delayToRoom);
    c.number(s.chorusRate, 0, 26); c.number(s.chorusDepth, 0, 0.02f);
    c.number(s.chorusDelay, 0, 0.026f); c.number(s.chorusFeedback, -0.9f, 0.9f);
    c.number(s.delayLevel, 0, 2); c.number(s.delayTime, 0, 1);
    c.number(s.delayFeedback, -0.95f, 0.95f);
    c.number(s.leftRatio, 0, 5); c.number(s.rightRatio, 0, 5);
    c.number(s.centerLevel); c.number(s.leftLevel); c.number(s.rightLevel);
    c.number(s.returnPan, -1, 1); c.number(s.chorusPan, -1, 1);
    c.flag(s.delayEnabled); c.byte(s.reverbType); c.byte(s.chorusType);

    auto &v = m.variation;
    c.byte(v.type); c.byte(v.part); c.byte(v.inputs, 0, 2); c.flag(v.system);
    c.require(v.part < 32 || v.part == 127);
    c.number(v.level, 0, 2); c.number(v.pan, -1, 1);
    c.number(v.toRoom, 0, 2); c.number(v.toChorus, 0, 2);
    c.number(v.dry); c.number(v.wet); c.number(v.damping); c.number(v.extra);
    for (auto &time : v.times) {
        c.word(time, v.type >= 7 ? 3550 : 7150);
        c.require(time > 0);
    }
    c.number(v.feedback.l, -0.95f, 0.95f); c.number(v.feedback.r, -0.95f, 0.95f);
    c.require(c.offset() - start == moduleSize);
}

void fields(Codec &c, MIDIStream &s) {
    const auto start = c.offset();
    c.byte(s.running, 0, 0xef); c.byte(s.first);
    c.flag(s.pending); c.flag(s.exclusive); c.flag(s.overflow);
    c.word(s.length, s.sysex.size());
    c.require(!s.running || (s.running >= 0x80 && !s.exclusive));
    c.require(!s.pending || (s.running && (s.running & 0xe0) != 0xc0));
    c.require(s.pending || !s.first);
    c.require(!s.length || s.exclusive);
    c.require(!s.overflow || s.length == s.sysex.size());
    for (size_t i = 0; i < s.sysex.size(); ++i) c.byte(s.sysex[i], 0, i < s.length ? 127 : 0);
    c.require(c.offset() - start == streamSize);
}

void fields(Codec &c, ToneAddress &tone) {
    c.byte(tone.source, ToneAddress::none, ToneAddress::direct);
    auto &r = tone.request;
    c.byte(r.map, 0, NEIRO_MT32); c.byte(r.kind, 0, NEIRO_SFX_KIT);
    c.byte(r.msb); c.byte(r.lsb); c.byte(r.program); c.byte(tone.previousLSB);
    c.word(tone.bank); c.word(tone.program);
    c.require(tone.source == ToneAddress::direct || (!tone.bank && !tone.program));
    c.require(r.kind < NEIRO_SFX || r.map == NEIRO_XG);
    if (tone.source != ToneAddress::midi)
        c.require(!r.map && !r.kind && !r.msb && !r.lsb && !r.program && !tone.previousLSB);
}

// 0 = melodic, 1 = this part's private setup, 2..5 = shared setup 1..4.
void fields(Codec &c, Channel &ch, uint8_t &drum, uint8_t profile) {
    const auto start = c.offset();
    for (auto &x : ch.cc) c.byte(x);
    for (auto &x : ch.pressure) c.byte(x);
    uint32_t receive = uint32_t(ch.receive.to_ulong());
    c.uint32(receive);
    c.require((receive >> receiveCount) == 0);
    ch.receive = receive;
    c.byte(ch.input); c.byte(ch.aftertouch);

    auto &s = ch.selection;
    c.byte(s.map, 0, NEIRO_MT32); c.byte(s.kind, 0, NEIRO_SFX_KIT);
    c.byte(s.msb); c.byte(s.lsb); c.byte(s.program, 0, 255);
    c.byte(s.resolution, 0, NEIRO_DIRECT); c.byte(s.reason, 0, NEIRO_DRUM_BANK);
    fields(c, ch.tone); fields(c, ch.kitTone);
    c.byte(ch.program, 0, 255); c.byte(ch.rhythm, 0, profile == NEIRO_XG ? 5 : 2);
    c.byte(ch.mapZero, 1, 3); c.byte(ch.lastLSB); c.byte(ch.kitProgram);
    c.byte(drum, 0, 5);
    c.require(!drum || ch.rhythm);
    c.require(ch.tone.source == ToneAddress::direct || ch.program < 128);
    c.require(s.program < 128 || ch.tone.source == ToneAddress::direct);

    c.byte(ch.paramMSB); c.byte(ch.paramLSB); c.byte(ch.assignment, 0, 2);
    c.flag(ch.nrpn); c.flag(ch.mono); c.flag(ch.randomPan);
    c.word(ch.bend, 16383); c.byte(ch.bendSemitones, -24, 127); c.byte(ch.bendCents, 0, 99);
    c.word(ch.fine, 16383); c.byte(ch.coarse); c.byte(ch.shift, -24, 24);
    c.number(ch.detuneHz, -13, 13);
    c.byte(ch.lowKey); c.byte(ch.highKey); c.byte(ch.dry);
    c.byte(ch.velocityDepth); c.byte(ch.velocityOffset);
    c.byte(ch.lowVelocity); c.byte(ch.highVelocity);
    c.byte(ch.lastKey, -1, 127); c.byte(ch.portamentoSource, -1, 127);
    for (auto &x : ch.scale) c.byte(x, -64, 63);
    for (auto &x : ch.modify) c.byte(x, -64, 63);
    c.require(c.offset() - start == channelSize);
}

void fields(Codec &c, DrumSetup &drum) {
    const auto start = c.offset();
    fields(c, drum.tone);
    for (auto &k : drum.keys) {
        c.byte(k.coarse, -127, 127); c.byte(k.fine, -64, 63);
        c.byte(k.level); c.byte(k.pan); c.byte(k.reverb); c.byte(k.chorus);
        c.byte(k.delay); c.byte(k.group);
        c.byte(k.cutoff, -64, 63); c.byte(k.resonance, -64, 63);
        c.byte(k.attack, -64, 63); c.byte(k.decay, -64, 63); c.byte(k.release, -64, 63);
        c.flag(k.noteOn); c.flag(k.noteOff); c.flag(k.single);
    }
    c.require(c.offset() - start == drumSize);
}

// Staging keeps failures atomic without allocating a second set of sample or
// delay buffers. No live pointers, voices or history are read from the wire.
struct Image {
    bool dual = false;
    uint32_t serial = 0; // random-pan sequence, independent of sounding notes
    std::array<ModuleState, 2> modules;
    std::array<MIDIStream, 2> streams;
    std::array<Channel, 32> channels;
    std::array<uint8_t, 32> drumIDs{};
    std::array<DrumSetup, 4> shared;
    std::array<DrumSetup, 32> local;

    void transfer(Codec &c) {
        c.flag(dual);
        c.uint32(serial);
        for (auto &m : modules) fields(c, m);
        for (auto &s : streams) fields(c, s);
        for (size_t i = 0; i < channels.size(); ++i) {
            auto profile = modules[dual ? i / 16 : 0].profile;
            fields(c, channels[i], drumIDs[i], profile);
        }
        for (auto &d : shared) fields(c, d);
        for (auto &d : local) fields(c, d);
        c.require(c.offset() == imageSize);
    }

    void capture(const NeiroSynth &s) {
        dual = s.dual;
        serial = uint32_t(s.noteSerial);
        for (unsigned i = 0; i <= unsigned(dual); ++i) {
            const auto &m = s.modules[i];
            modules[i] = {m.profile, m.master, m.attenuation, m.pan, m.tuning, m.transpose,
                          m.effects.mtReverb, m.effects.settings, m.effects.variation.settings()};
        }
        streams = s.streams;
        for (auto &stream : streams) {
            if (!stream.pending) stream.first = 0;
            // Never persist bytes from an earlier, completed SysEx message.
            if (stream.overflow) stream.sysex.fill(0);
            else std::fill(stream.sysex.begin() + stream.length, stream.sysex.end(), 0);
        }
        channels = s.channels;
        for (size_t i = 0; i < channels.size(); ++i) {
            auto ptr = channels[i].drum;
            if (!ptr) continue;
            if (ptr == &s.localDrums[i]) drumIDs[i] = 1;
            for (size_t j = 0; j < s.sharedDrums.size(); ++j)
                if (ptr == &s.sharedDrums[j]) drumIDs[i] = uint8_t(j + 2);
            if (!drumIDs[i]) throw Invalid{};
        }
        shared = s.sharedDrums;
        local = s.localDrums;
    }

    Choice resolve(const NeiroSynth &s, const ToneAddress &tone) const {
        if (tone.source == ToneAddress::direct) {
            if (auto p = s.bank->find(tone.bank, tone.program)) return {p, NEIRO_DIRECT};
            return {nullptr, NEIRO_SILENT, 0, NEIRO_MISSING_PRESET};
        }
        if (tone.source == ToneAddress::midi) {
            auto choice = s.mapping.resolve(tone.request, tone.previousLSB);
            // A fresh target does not have a previous voice to retain.
            if (choice.resolution == NEIRO_RETAINED) choice.resolution = NEIRO_SILENT;
            return choice;
        }
        return {nullptr, NEIRO_SILENT};
    }

    void bind(const NeiroSynth &s) {
        for (auto &d : shared) d.preset = resolve(s, d.tone).preset;
        for (auto &d : local) d.preset = resolve(s, d.tone).preset;
        for (size_t i = 0; i < channels.size(); ++i) {
            auto &ch = channels[i];
            const auto &m = modules[dual ? i / 16 : 0];
            ch.masterCents = m.tuning + m.transpose * 100.f;
            ch.lastKit = resolve(s, ch.kitTone).preset;
            auto choice = resolve(s, ch.tone);
            ch.preset = choice.preset;
            auto &sel = ch.selection;
            // A retained request describes what was ignored. Resolve the
            // previously committed tone and keep the ignored request visible.
            if (sel.resolution == NEIRO_RETAINED || ch.tone.source == ToneAddress::none) continue;
            if (ch.tone.source == ToneAddress::midi) {
                const auto &r = ch.tone.request;
                if (r.map == NEIRO_XG && r.kind == NEIRO_MELODIC && ch.preset)
                    ch.lastLSB = choice.variation;
                if (r.kind == NEIRO_DRUM && r.program != sel.program) {
                    sel.resolution = ch.preset ? NEIRO_FALLBACK : NEIRO_SILENT;
                    continue;
                }
            }
            sel.resolution = choice.resolution;
            sel.reason = choice.reason;
        }
    }

    void commit(NeiroSynth &s) const noexcept {
        for (auto &voice : s.voices) voice.region = nullptr;
        s.voices.trim();
        s.dual = dual;
        s.skipping = false;
        s.noteSerial = serial;
        for (size_t i = 0; i < modules.size(); ++i) {
            const auto &m = modules[i];
            auto &out = s.modules[i];
            out.profile = m.profile;
            out.master = m.master;
            out.attenuation = m.attenuation;
            out.pan = m.pan;
            out.tuning = m.tuning;
            out.transpose = m.transpose;
            out.effects.clear();
            out.effects.mtReverb = m.mtReverb;
            out.effects.settings = m.fx;
            out.effects.variation.restore(m.variation);
        }
        s.streams = streams;
        s.sharedDrums = shared;
        s.localDrums = local;
        s.channels = channels;
        for (size_t i = 0; i < channels.size(); ++i) {
            auto id = drumIDs[i];
            s.channels[i].drum = !id ? nullptr : id == 1 ? &s.localDrums[i] : &s.sharedDrums[id - 2];
        }
    }
};
} // namespace

size_t neiro_synth_snapshot_size(const NeiroSynth *synth) {
    return synth ? imageSize : 0;
}

size_t neiro_synth_snapshot(const NeiroSynth *synth, void *buffer, size_t capacity) {
    if (!synth || !buffer || capacity < imageSize) return 0;
    try {
        auto state = std::make_unique<Image>();
        state->capture(*synth);
        auto bytes = static_cast<uint8_t *>(buffer);
        Codec writer(bytes);
        uint32_t crc = 0;
        writer.header(crc);
        state->transfer(writer);
        crc = checksum(bytes + headerSize, imageSize - headerSize);
        Codec(bytes).header(crc);
        return imageSize;
    } catch (...) { return 0; }
}

int neiro_synth_restore(NeiroSynth *synth, const void *buffer, size_t size) {
    if (!synth || !buffer || size != imageSize) return 0;
    try {
        auto bytes = static_cast<const uint8_t *>(buffer);
        Codec reader(bytes);
        uint32_t crc = 0;
        reader.header(crc);
        if (crc != checksum(bytes + headerSize, imageSize - headerSize)) return 0;
        auto state = std::make_unique<Image>();
        state->transfer(reader);
        state->bind(*synth);
        state->commit(*synth);
        return 1;
    } catch (...) { return 0; }
}
