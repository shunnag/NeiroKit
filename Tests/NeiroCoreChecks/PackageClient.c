// SPDX-License-Identifier: MIT
// This host declares only the NeiroCore SwiftPM product and has no Swift files.
#undef NDEBUG
#include <NeiroCore.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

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
    free(snapshot);
    neiro_synth_free(synth);
    puts("C-only SwiftPM client linked NeiroCore, rendered a note and restored a snapshot");
}
