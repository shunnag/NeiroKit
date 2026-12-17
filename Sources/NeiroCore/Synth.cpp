// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include "Diagnostic.hpp"
#include <limits>

using neiro::Mix;
namespace {
constexpr size_t blockSize = Mix::blockSize;
}

// Most parts are dry or have just reverb. Pick the last send needed
// once per voice so the vector loop never reads or writes unused buses.
template<unsigned last>
void neiro::Mix::add(const neiro::Voice &v, const float *samples, size_t n, bool insert) {
    auto *l = insert ? insertL : left;
    auto *r = insert ? insertR : right;
    sends = std::max(sends, insert ? 3u : last);
    for (size_t i = 0; i < n; ++i) {
        const float sample = samples[i];
        l[i] += sample * v.left * v.dry;
        r[i] += sample * v.right * v.dry;
        if constexpr (last >= 1) room[i] += sample * v.reverbSend;
        if constexpr (last >= 2) chorus[i] += sample * v.chorusSend;
        if constexpr (last >= 3) delay[i] += sample * v.delaySend;
    }
}

// All destinations use the same voice, effects and timing path. Stride is 1
// for separate channels and 2 for adjacent samples in an interleaved buffer.
template<size_t stride, bool add>
void NeiroSynth::render(float *outL, float *outR, size_t frames) {
    if (frames) skipping = false;
    while (frames) {
        if (silent()) {
            if constexpr (!add) {
                if constexpr (stride == 2) std::fill_n(outL, 2 * frames, 0.f);
                else {
                    std::fill_n(outL, frames, 0.f);
                    std::fill_n(outR, frames, 0.f);
                }
            }
            return;
        }
        size_t count = std::min(blockSize, frames);
        Mix mix[2]{};
        for (auto &v : voices) {
            if (!v.region) continue;
            auto &m = mix[bus(v.channel)];
            bool insert = modules[bus(v.channel)].effects.variation.inserts(v.channel);
            // Separate the serial filter from the independent mix lanes.
            // This is scratch space for the current request, never lookahead.
            alignas(16) float samples[blockSize];
            const size_t active = v.render(*bank, rate, samples, count);
            if (v.delaySend) m.add<3>(v, samples, active, insert);
            else if (v.chorusSend) m.add<2>(v, samples, active, insert);
            else if (v.reverbSend) m.add<1>(v, samples, active, insert);
            else m.add<0>(v, samples, active, insert);
        }
        voices.trim();
        for (unsigned b = 0; b <= unsigned(dual); ++b) {
            auto &m = mix[b];
            auto &module = modules[b];
            const float scale = gain * module.master * module.attenuation;
            const float left = scale * std::min(1.f, 1 - module.pan);
            const float right = scale * std::min(1.f, 1 + module.pan);
            // A dry or idle block can bypass every effect once all tails die.
            if (m.sends || module.effects.hasTail()) module.effects.apply(m, count);
            for (size_t i = 0; i < count; ++i) {
                auto &l = outL[stride * i];
                auto &r = outR[stride * i];
                l = (add || b ? l : 0.f) + m.left[i] * left;
                r = (add || b ? r : 0.f) + m.right[i] * right;
            }
        }
        frames -= count;
        if (frames) {
            outL += stride * count;
            outR += stride * count;
        }
    }
}

// Live.cpp uses these two render paths across translation units.
template void NeiroSynth::render<1, false>(float *, float *, size_t);
template void NeiroSynth::render<2, false>(float *, float *, size_t);

NeiroSynth *neiro_synth_create(const NeiroBank *bank, double rate, unsigned polyphony) {
    return neiro_synth_create_ex(bank, rate, polyphony, nullptr);
}
NeiroSynth *neiro_synth_create_ex(const NeiroBank *bank, double rate, unsigned polyphony,
                                  NeiroErrorInfo *info) {
    return neiro::attempt<NeiroSynth *>(info, nullptr, [&] {
        if (!bank) throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Missing bank"};
        if (!(rate >= 8000 && rate <= 384000) || !polyphony || polyphony > 1024)
            throw neiro::Failure{NEIRO_ERROR_ARGUMENT, "Expected 8000-384000 Hz and 1-1024 voices"};
        return new NeiroSynth(*bank, rate, polyphony);
    });
}

void neiro_synth_free(NeiroSynth *synth) { delete synth; }
void neiro_synth_reset(NeiroSynth *synth) { if (synth) synth->reset(); }
void neiro_synth_set_gain(NeiroSynth *synth, float gain) {
    if (synth && std::isfinite(gain)) synth->gain = std::clamp(gain, 0.f, 16.f);
}
size_t neiro_synth_active_voices(const NeiroSynth *synth) {
    if (!synth) return 0;
    return std::count_if(synth->voices.begin(), synth->voices.end(), [](const auto &v){ return v.region != nullptr; });
}
void neiro_synth_write_port(NeiroSynth *synth, unsigned port, uint8_t byte) {
    if (synth && port < 2) synth->write(port, byte);
}
void neiro_synth_send_port(NeiroSynth *synth, unsigned port, const uint8_t *bytes, size_t count) {
    if (synth && port < 2 && bytes) for (size_t i = 0; i < count; ++i) synth->write(port, bytes[i]);
}
void neiro_synth_write(NeiroSynth *synth, uint8_t byte) { neiro_synth_write_port(synth, 0, byte); }
void neiro_synth_send(NeiroSynth *synth, const uint8_t *bytes, size_t count) {
    neiro_synth_send_port(synth, 0, bytes, count);
}
void neiro_synth_release_notes(NeiroSynth *synth) {
    if (synth) for (unsigned i = 0; i < synth->channels.size(); ++i) synth->release(i, true);
}
void neiro_synth_advance(NeiroSynth *synth, size_t frames) {
    if (!synth || !frames) return;
    if (!synth->skipping) {
        for (auto &module : synth->modules) module.effects.clear();
        synth->skipping = true;
    }
    for (auto &voice : synth->voices) if (voice.region) voice.advance(frames, synth->rate);
    synth->voices.trim();
}
void neiro_synth_render(NeiroSynth *synth, float *pcm, size_t frames) {
    if (synth && pcm && frames) synth->render<2, false>(pcm, pcm + 1, frames);
}
void neiro_synth_render_planar(NeiroSynth *synth, float *left, float *right, size_t frames) {
    if (synth && left && right) synth->render<1, false>(left, right, frames);
}
void neiro_synth_mix_f32(NeiroSynth *synth, float *pcm, size_t frames) {
    if (synth && pcm && frames) synth->render<2, true>(pcm, pcm + 1, frames);
}
void neiro_synth_mix_planar(NeiroSynth *synth, float *left, float *right, size_t frames) {
    if (synth && left && right) synth->render<1, true>(left, right, frames);
}
void neiro_synth_mix_i32(NeiroSynth *synth, int32_t *pcm, size_t frames) {
    if (!synth || !pcm) return;
    float block[blockSize * 2];
    while (frames) {
        if (synth->silent()) {
            synth->skipping = false;
            return;
        }
        size_t n = std::min(frames, blockSize);
        synth->render<2, false>(block, block + 1, n);
        // A NaN contributes silence. Select it before rounding so Clang
        // can convert consecutive samples together. Double keeps every
        // bit of the existing Int32 mix until the final saturation.
        for (size_t i = 0; i < 2 * n; ++i) {
            const double x = std::isnan(block[i]) ? 0 : block[i];
            const double value = std::round(x * 32768.) + pcm[i];
            pcm[i] = int32_t(std::fmax(double(INT32_MIN), std::fmin(double(INT32_MAX), value)));
        }
        pcm += n * 2;
        frames -= n;
    }
}
