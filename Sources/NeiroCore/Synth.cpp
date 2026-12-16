// SPDX-License-Identifier: MIT
#include "Synth.hpp"
#include <limits>

namespace {
constexpr size_t blockSize = 64;
}

void NeiroSynth::render(float *pcm, size_t frames) {
    while (frames) {
        size_t count = std::min(blockSize, frames);
        float room[blockSize]{}, chorus[blockSize]{};
        std::fill_n(pcm, count * 2, 0.f);
        for (auto &v : voices) {
            if (!v.region) continue;
            for (size_t i = 0; i < count && v.region; ++i) {
                float sample = v.next(*bank, rate);
                pcm[2 * i] += sample * v.left;
                pcm[2 * i + 1] += sample * v.right;
                room[i] += sample * v.reverbSend;
                chorus[i] += sample * v.chorusSend;
            }
        }
        for (size_t i = 0; i < count; ++i) {
            effects.apply(room[i], chorus[i], pcm[2 * i], pcm[2 * i + 1]);
            pcm[2 * i] *= gain * master;
            pcm[2 * i + 1] *= gain * master;
        }
        frames -= count;
        pcm += 2 * count;
    }
}

NeiroSynth *neiro_synth_create(const NeiroBank *bank, double rate, unsigned polyphony) {
    if (!bank || !(rate >= 8000 && rate <= 384000) || !polyphony || polyphony > 1024) return nullptr;
    try { return new NeiroSynth(*bank, rate, polyphony); }
    catch (...) { return nullptr; }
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
void neiro_synth_write(NeiroSynth *synth, uint8_t byte) { if (synth) synth->write(byte); }
void neiro_synth_send(NeiroSynth *synth, const uint8_t *bytes, size_t count) {
    if (synth && bytes) for (size_t i = 0; i < count; ++i) synth->write(bytes[i]);
}
int neiro_synth_select(NeiroSynth *synth, unsigned channel, unsigned bank, unsigned program) {
    if (!synth || channel >= 16) return 0;
    auto preset = synth->bank->find(bank, program);
    if (!preset) return 0;
    auto &ch = synth->channels[channel];
    ch.preset = preset;
    ch.program = program;
    ch.drums = bank == 128;
    ch.cc[0] = (bank < 128 && !synth->xg) ? bank : 0;
    ch.cc[32] = (bank < 128 && synth->xg) ? bank : 0;
    return 1;
}
void neiro_synth_release_notes(NeiroSynth *synth) {
    if (synth) for (unsigned i = 0; i < 16; ++i) synth->release(i, true);
}
void neiro_synth_render(NeiroSynth *synth, float *pcm, size_t frames) {
    if (synth && pcm) synth->render(pcm, frames);
}
void neiro_synth_mix_i32(NeiroSynth *synth, int32_t *pcm, size_t frames) {
    if (!synth || !pcm) return;
    float block[blockSize * 2];
    while (frames) {
        size_t n = std::min(frames, blockSize);
        synth->render(block, n);
        for (size_t i = 0; i < 2 * n; ++i) {
            double value = std::round(block[i] * 32768.) + pcm[i];
            pcm[i] = int32_t(std::clamp(value, double(INT32_MIN), double(INT32_MAX)));
        }
        pcm += n * 2;
        frames -= n;
    }
}
