// SPDX-License-Identifier: MIT
#ifndef NEIRO_CORE_H
#define NEIRO_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NeiroBank NeiroBank;
typedef struct NeiroSynth NeiroSynth;

/* Opens a local, uncompressed SF2. The sample pool is mapped read-only.
 * Keep the file unmodified while any bank or synth using it exists.
 * On failure, returns NULL and optionally writes a NUL-terminated message. */
NeiroBank *neiro_bank_open(const char *path, char *error, size_t capacity);
void neiro_bank_free(NeiroBank *bank);
const char *neiro_bank_name(const NeiroBank *bank);
unsigned neiro_bank_bit_depth(const NeiroBank *bank);
size_t neiro_bank_preset_count(const NeiroBank *bank);
/* Pointers to names remain valid until neiro_bank_free. NULL for invalid index. */
const char *neiro_bank_preset(const NeiroBank *bank, size_t index,
                              uint16_t *number, uint16_t *program);

/* Synths retain their bank. Each synth belongs to one serial caller. Independent
 * synths can share the same bank, even on different threads. Output is stereo.
 * Sample rate 8000..384000 Hz, polyphony 1..1024 sample voices. */
NeiroSynth *neiro_synth_create(const NeiroBank *bank, double rate, unsigned polyphony);
void neiro_synth_free(NeiroSynth *synth);
void neiro_synth_reset(NeiroSynth *synth);
/* Host gain is linear, clamped to 0..16, and initially 0.5. Resets preserve
 * this value. The host should limit the final mix when converting to PCM16. */
void neiro_synth_set_gain(NeiroSynth *synth, float gain);
size_t neiro_synth_active_voices(const NeiroSynth *synth);

/* Stream MIDI 1.0 bytes including running status, real-time bytes and SysEx.
 * Calls need not coincide with message boundaries. Render up to the event time
 * before writing. Channels passed directly to the API are zero-based. */
void neiro_synth_write(NeiroSynth *synth, uint8_t byte);
void neiro_synth_send(NeiroSynth *synth, const uint8_t *bytes, size_t count);
int neiro_synth_select(NeiroSynth *synth, unsigned channel, unsigned bank, unsigned program);
void neiro_synth_release_notes(NeiroSynth *synth);

/* Render replaces 2 * frames floats. Mix adds to 2 * frames signed 32-bit
 * samples in the host's 16-bit PCM scale, preserving headroom for other chips.
 * Neither operation allocates. Samples may fault in from the mapped file.
 * Run on an emulation/producer thread, outside the hardware render callback. */
void neiro_synth_render(NeiroSynth *synth, float *interleaved, size_t frames);
void neiro_synth_mix_i32(NeiroSynth *synth, int32_t *interleaved, size_t frames);

#ifdef __cplusplus
}
#endif
#endif
