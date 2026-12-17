// SPDX-License-Identifier: MIT
// Link NP2A's real MPU-98II and mixer with just enough host services for a
// deterministic UART check. This file is test-only and never goes in NP2Core.
#define NP2A_PORT_SOURCE 1
#include "NeiroPort.h"
#include <cpucore.h>
#include <pccore.h>
#include <io/iocore.h>
#include <cbus/mpu98ii.h>
#include <sound/fmboard.h>
#include <sound/sound.h>
#include <sound/beep.h>
#include <soundmng.h>
#include <common/wavefile.h>
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

PCCORE pccore;
NP2CFG np2cfg;
#if defined(CPUCORE_IA32)
I386CORE i386core;
#else
I286CORE i286core;
#endif
SOUNDID g_nSoundID;
_CS4231 cs4231;
static NeiroPort midi;

COMMNG commng_create(UINT device, BOOL onReset) {
    (void)onReset;
    assert(device == COMCREATE_MPU98II);
    return neiro_port_open(&midi);
}
void commng_destroy(COMMNG device) { if (device) device->release(device); }

enum { frames = 256 };
UINT soundmng_create(UINT rate, UINT ms) { (void)rate; (void)ms; return frames; }
void soundmng_destroy(void) {}
void soundmng_stop(void) {}
void soundmng_reset(void) {}
void soundmng_sync(void) {}
void beep_eventreset(void) {}
void pic_setirq(REG8 irq) { (void)irq; }
void pic_resetirq(REG8 irq) { (void)irq; }
void nevent_set(NEVENTID id, SINT32 clocks, NEVENTCB callback, NEVENTPOSITION pos) {
    (void)id; (void)clocks; (void)callback; (void)pos;
}
BOOL nevent_iswork(NEVENTID id) { (void)id; return FALSE; }
void nevent_reset(NEVENTID id) { (void)id; }
BRESULT iocore_attachout(UINT p, IOOUT fn) { (void)p; (void)fn; return SUCCESS; }
BRESULT iocore_attachinp(UINT p, IOINP fn) { (void)p; (void)fn; return SUCCESS; }
WAVEFILEH wavefile_create(const OEMCHAR *name, UINT hz, UINT bits, UINT channels) {
    (void)name; (void)hz; (void)bits; (void)channels; return NULL;
}
UINT wavefile_write(WAVEFILEH h, const void *buf, UINT bytes) {
    (void)h; (void)buf; (void)bytes; return 0;
}
void wavefile_close(WAVEFILEH h) { (void)h; }

// A known contribution from a second source verifies that MIDI is additive.
static void SOUNDCALL other_source(void *unused, SINT32 *pcm, UINT count) {
    (void)unused;
    for (UINT i = 0; i < count * 2; ++i) pcm[i] += 123;
}

// Compare the complete stereo mix between the two builds, without storing
// any samples. Include the quiet prefix before a mid-buffer UART write.
static uint64_t mixHash;
static size_t mixedFrames;

static const SINT32 *lock_mix(void) {
    const SINT32 *buffer = sound_pcmlock();
    assert(buffer);
    for (int i = 0; i < frames * 2; ++i) {
        mixHash ^= (uint32_t)buffer[i];
        mixHash *= UINT64_C(1099511628211);
    }
    mixedFrames += frames;
    return buffer;
}

static int pull(unsigned batches) {
    int peak = 0;
    for (unsigned i = 0; i < batches; ++i) {
        const SINT32 *buffer = lock_mix();
        for (int j = 0; j < frames * 2; ++j) {
            int value = abs(buffer[j] - 123);
            if (value > peak) peak = value;
        }
        sound_pcmunlock(buffer);
    }
    return peak;
}

static void uart(const UINT8 *bytes, size_t count) {
    for (size_t j = 0; j < count; ++j) mpu98ii_o0(mpu98.port, bytes[j]);
}

#if NEIRO_PORT_EXTENDED
static void report(const NeiroErrorInfo *info) {
    // A real UI can localize by code. Keep the detailed text for diagnostics.
    const char *hint;
    switch (info->code) {
    case NEIRO_ERROR_IO: hint = "Check the file and read access"; break;
    case NEIRO_ERROR_NOT_SF2: case NEIRO_ERROR_UNSUPPORTED: case NEIRO_ERROR_CORRUPT:
        hint = "Choose an uncompressed SoundFont 2 file"; break;
    case NEIRO_ERROR_OUT_OF_MEMORY: hint = "Try a smaller bank or lower polyphony"; break;
    case NEIRO_ERROR_PROFILE: hint = "Check the MIDI profile"; break;
    case NEIRO_ERROR_ARGUMENT: hint = "Check the audio settings"; break;
    default: hint = "Check the synthesizer configuration"; break;
    }
    fprintf(stderr, "%s (%d): %s\n", hint, (int)info->code, info->message);
}

static void configure(unsigned profile, const NeiroMappingRule *rules, size_t count) {
    NeiroErrorInfo info;
    int ok = neiro_synth_configure_ex(midi.synth, profile, 0, rules, count, &info);
    if (!ok) report(&info);
    assert(ok && info.code == NEIRO_OK);
}

static void verify_discard(void) {
    const UINT8 chord[] = {0x90, 60, 100, 64, 100, 67, 100};
    neiro_port_set_discard(&midi, 1);
    uart(chord, sizeof chord);
    assert(neiro_synth_active_voices(midi.synth) > 0);
    assert(pull(8) == 0); // The second source still contributes 123.
    neiro_port_set_discard(&midi, 0);
    uart(chord, sizeof chord);
    assert(pull(48) > 0);
    mpu98ii_midipanic();
    assert(pull(2) == 0);
    puts("MPU-98II UART -> discarded MIDI preserves other sources, mix resumes OK");
}
#else
static void configure(unsigned profile, const NeiroMappingRule *rules, size_t count) {
    assert(neiro_synth_configure(midi.synth, profile, 0, rules, count));
}
#endif

static void verify_maps(void) {
    // One synth, one UART. Resets from the guest keep the host's policy.
    const NeiroMappingRule mute = {
        .map = NEIRO_XG, .kind = NEIRO_SFX, .program = 2, .silent = 1
    };
    configure(NEIRO_SC88, &mute, 1);
    const UINT8 xg[] = {0xf0, 0x43, 0x10, 0x4c, 0, 0, 0x7e, 0, 0xf7,
                        0xb0, 0, 64, 32, 0, 0xc0, 2, 0x90, 60, 100};
    uart(xg, sizeof xg);
    NeiroSelection picked;
    assert(neiro_synth_selection(midi.synth, 0, &picked));
    assert(picked.map == NEIRO_XG && picked.kind == NEIRO_SFX);
    assert(picked.resolution == NEIRO_RULE && !picked.has_preset && pull(2) == 0);
    const UINT8 gs[] = {0xf0, 0x41, 0x10, 0x42, 0x12, 0x40, 0, 0x7f, 0, 0x41, 0xf7};
    uart(gs, sizeof gs);
    assert(neiro_synth_selection(midi.synth, 0, &picked) && picked.map == NEIRO_SC88);
    const UINT8 change[] = {0xb0, 0, 0, 32, 1, 0xc0, 0, 0x90, 60, 100, 64, 100, 67, 100};
    uart(change, sizeof change);
    assert(neiro_synth_selection(midi.synth, 0, &picked) && picked.map == NEIRO_SC55_MAP);
    assert(picked.has_preset && pull(48) > 0);
    mpu98ii_midipanic();
    assert(pull(2) == 0);
    assert(neiro_synth_selection(midi.synth, 0, &picked) && picked.map == NEIRO_SC88);
    puts("MPU-98II UART -> XG custom mute, GS reset, SC-55 map, host reset OK");
}

#if NEIRO_VERSION_MAJOR > 0 || NEIRO_VERSION_MINOR >= 5
static void verify_checkpoint(void) {
    configure(NEIRO_MT32, NULL, 0);
    const UINT8 muted[] = {0x90, 60, 100};
    uart(muted, sizeof muted); // Channel 1 is initially unused.
    assert(pull(2) == 0);
    // Move part 1 to channel 1 and stop halfway through a Note On.
    const UINT8 start[] = {0xf0, 0x41, 0x10, 0x16, 0x12, 0x10, 0, 0x0d, 0, 0x63, 0xf7,
                           0xc0, 0, 0x90, 60};
    uart(start, sizeof start);
    sound_sync();
    size_t size = neiro_synth_snapshot_size(midi.synth);
    void *state = malloc(size);
    assert(state && size && neiro_synth_snapshot(midi.synth, state, size) == size);
    const UINT8 finish[] = {100, 64, 100, 67, 100};
    uart(finish, sizeof finish);
    int peak = pull(48);
    assert(peak > 0);

    mpu98ii_midipanic();
    assert(pull(2) == 0);
    assert(neiro_synth_restore(midi.synth, state, size));
    free(state);
    NeiroSelection tone;
    assert(neiro_synth_selection(midi.synth, 1, &tone));
    assert(tone.map == NEIRO_MT32 && tone.program == 0 && !neiro_synth_active_voices(midi.synth));
    uart(finish, sizeof finish);
    assert(pull(48) == peak);
    puts("MPU-98II UART -> MT-32 part assignment, snapshot and Note On continuation OK");
}
#endif

static void verify(unsigned rate, const NeiroBank *bank) {
    mixHash = UINT64_C(14695981039346656037);
    mixedFrames = 0;
    assert(sound_create(rate, 20) == SUCCESS);
    sound_changeclock();
#if NEIRO_PORT_EXTENDED
    NeiroErrorInfo info;
    int ok = neiro_port_configure_ex(&midi, bank, rate, NEIRO_AUTO, &info);
    if (!ok) report(&info);
    NeiroSynth *original = midi.synth;
    assert(ok && info.code == NEIRO_OK && original);
    assert(!neiro_port_configure_ex(&midi, bank, 0, NEIRO_AUTO, &info));
    assert(info.code == NEIRO_ERROR_ARGUMENT && midi.synth == original);
    assert(!neiro_port_configure_ex(&midi, bank, rate, 255, &info));
    assert(info.code == NEIRO_ERROR_PROFILE && midi.synth == original);
#else
    assert(neiro_port_configure(&midi, bank, rate));
    assert(!neiro_port_configure(&midi, bank, 0));
    assert(midi.synth);
#endif
    mpu98ii_construct();
    int reference = 0;
    for (int pass = 0; pass < 3; ++pass) {
        // The user's MIDI level should survive both a host reset and GM System On.
        if (pass == 2) neiro_synth_set_gain(midi.synth, 0.25f);
        sound_reset();
        sound_streamregist(NULL, other_source);
        neiro_port_register(&midi);
        mpu98ii_reset(&np2cfg);
        mpu98ii_bind();
        mpu98ii_o2(mpu98.port + 2, 0x3f); // UART mode
        assert(mpu98.mode);
        assert(pull(2) == 0);
        // Let 2.5 ms of guest time pass before the first byte. A write must
        // preserve samples already due, even within one 256-frame buffer.
        CPU_CLOCK += pccore.realclock / 400;
        UINT8 bytes[] = {0xf0, 0x7e, 0x7f, 0x09, 0x01, 0xf7,
                         0xc0, 0, 0x90, 60, 100, 64, 100, 67, 100};
        uart(bytes, sizeof bytes);
        const SINT32 *first = lock_mix();
        for (unsigned j = 0; j < 2 * (rate / 400); ++j) assert(first[j] == 123);
        sound_pcmunlock(first);
        int peak = pull(rate / frames / 4);
        printf("MPU-98II UART -> COMMNG -> mixer: %u Hz, pass %d, peak %d\n", rate, pass + 1, peak);
        if (pass == 0) {
            assert(peak > 0);
            reference = peak;
        } else if (pass == 1) {
            assert(peak == reference);
        } else {
            // Rounding the 16-bit contribution can change the result by one.
            long long delta = 2LL * peak - reference;
            assert(delta >= -1 && delta <= 1);
        }
        mpu98ii_midipanic();
        assert(pull(2) == 0);
    }
#if NEIRO_PORT_EXTENDED
    verify_discard();
#endif
    verify_maps();
#if NEIRO_VERSION_MAJOR > 0 || NEIRO_VERSION_MINOR >= 5
    verify_checkpoint();
#endif
    mpu98ii_destruct();
    assert(pull(2) == 0);
    sound_destroy();
    neiro_port_dispose(&midi);
    printf("PCM %u Hz, %zu stereo frames, checksum %016llx\n",
           rate, mixedFrames, (unsigned long long)mixHash);
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
#if NEIRO_PORT_EXTENDED
    int fd = open(argv[1], O_RDONLY | O_CLOEXEC);
    if (fd < 0) { perror("open"); return 1; }
    NeiroErrorInfo info;
    NeiroBank *bank = neiro_bank_open_fd(fd, NEIRO_BANK_MAPPED, &info);
    int closed = close(fd); // The synchronous open borrows fd, even on failure.
    if (!bank) { report(&info); return 1; }
    if (closed != 0) { perror("close"); neiro_bank_free(bank); return 1; }
    assert(info.code == NEIRO_OK);
#else
    char error[256];
    NeiroBank *bank = neiro_bank_open(argv[1], error, sizeof error);
    if (!bank) { fprintf(stderr, "%s\n", error); return 1; }
#endif
    pccore.realclock = 8000000;
    np2cfg.mpuenable = 1;
    verify(44100, bank);
    verify(48000, bank);
    neiro_bank_free(bank);
    return 0;
}
