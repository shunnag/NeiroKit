// SPDX-License-Identifier: MIT
// This host declares only the NeiroCore SwiftPM product and has no Swift files.
#undef NDEBUG
#include <NeiroCore.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

/* A host can re-attack its held keys while a GS reset is in flight.
   Finish only the remainder of the reset on the original MIDI stream. */
static void resume_during_reset(NeiroSynth *synth) {
    const uint8_t play[] = {0xc0, 1, 0x90, 69, 100};
    const uint8_t reset[] = {0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 0x7f, 0, 0x41, 0xf7};
    for (size_t split = 1; split < sizeof reset; split++) {
        neiro_synth_reset(synth);
        neiro_synth_send(synth, play, sizeof play);
        neiro_synth_send(synth, reset, split);
        size_t size = neiro_synth_snapshot_size(synth);
        void *bytes = malloc(size);
        assert(bytes && neiro_synth_snapshot(synth, bytes, size) == size);
        assert(neiro_synth_restore(synth, bytes, size));
        free(bytes);
        assert(neiro_synth_active_voices(synth) == 0);
        assert(neiro_synth_send_channel(synth, 0, 0x90, 69, 100));
        float stereo[1024];
        neiro_synth_render(synth, stereo, 512);
        float peak = 0;
        for (size_t i = 0; i < 1024; i++) peak = fmaxf(peak, fabsf(stereo[i]));
        assert(peak > 0.01f);
        NeiroSelection part;
        assert(neiro_synth_selection(synth, 0, &part) && part.program == 1);
        neiro_synth_send(synth, reset + split, sizeof reset - split);
        assert(neiro_synth_selection(synth, 0, &part) && part.program == 0);
        assert(neiro_synth_active_voices(synth) == 0);
    }
}

int main(int argc, char **argv) {
    assert(argc == 2);
    NeiroErrorInfo info = {0};
    NeiroBank *bank = neiro_bank_open_ex(argv[1], NEIRO_BANK_MAPPED, &info);
    assert(bank && info.code == NEIRO_OK);
    NeiroSynth *synth = neiro_synth_create(bank, 44000, 8);
    neiro_bank_free(bank);
    assert(synth);

    const uint8_t note[] = {0x90, 69, 127};
    neiro_synth_send(synth, note, sizeof note);
    float stereo[128] = {0};
    neiro_synth_render(synth, stereo, 64);
    assert(isfinite(stereo[50]) && stereo[50] > 0.01f);
    assert(stereo[50] == stereo[51]);

    size_t size = neiro_synth_snapshot_size(synth);
    assert(size == 87527);
    void *snapshot = malloc(size);
    assert(snapshot && neiro_synth_snapshot(synth, snapshot, size) == size);
    assert(neiro_synth_restore(synth, snapshot, size));
    assert(neiro_synth_active_voices(synth) == 0);
    /* Host gestures cannot replace a running status byte or break an
       unfinished SysEx on the original input. */
    assert(!neiro_synth_send_channel(NULL, 0, 0x90, 69, 100));
    assert(!neiro_synth_send_channel(synth, 2, 0x90, 69, 100));
    assert(!neiro_synth_send_channel(synth, 0, 0x7f, 69, 100));
    assert(!neiro_synth_send_channel(synth, 0, 0x90, 128, 100));
    assert(!neiro_synth_send_channel(synth, 0, 0x90, 69, 128));
    assert(!neiro_synth_send_channel(synth, 0, 0xc0, 1, 100));
    neiro_synth_write(synth, 69);
    assert(neiro_synth_send_channel(synth, 0, 0xc0, 1, 0));
    neiro_synth_write(synth, 117);
    assert(neiro_synth_active_voices(synth) == 1);
    assert(neiro_synth_send_channel(synth, 1, 0x90, 69, 114));
    assert(neiro_synth_active_voices(synth) == 2);
    free(snapshot);
    resume_during_reset(synth);
    neiro_synth_free(synth);
    puts("C-only SwiftPM client linked NeiroCore, rendered a note and restored a snapshot");
}
