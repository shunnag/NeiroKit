// SPDX-License-Identifier: MIT
#define NP2A_PORT_SOURCE 1
#include "NeiroPort.h"
#include <sound/sound.h>

static void SOUNDCALL mix(void *context, SINT32 *pcm, UINT frames) {
    NeiroPort *port = context;
    if (port->device.connect != COMCONNECT_MIDI) return;
#if NEIRO_PORT_EXTENDED
    if (port->discard) {
        neiro_synth_advance(port->synth, frames);
        return; // Do not zero other devices' contributions or advance twice.
    }
#endif
    neiro_synth_mix_i32(port->synth, pcm, frames);
}

static UINT send_byte(COMMNG device, UINT8 byte) {
    NeiroPort *port = (NeiroPort *)device;
    if (!port->synth || device->connect != COMCONNECT_MIDI) return 0;
    sound_sync(); // Render elapsed guest time with the previous MIDI state.
    neiro_synth_write(port->synth, byte);
    return 1; // One byte accepted, even when the message isn't complete yet.
}

static INTPTR message(COMMNG device, UINT code, INTPTR param) {
    (void)param;
    if (code == COMMSG_MIDIRESET) {
        sound_sync();
        neiro_synth_reset(((NeiroPort *)device)->synth);
    }
    return 0;
}

static void release(COMMNG device) {
    device->connect = COMCONNECT_OFF;
    neiro_synth_reset(((NeiroPort *)device)->synth);
}

static UINT read_none(COMMNG device, UINT8 *out) { (void)device; (void)out; return 0; }
static UINT ready(COMMNG device) { return device->connect == COMCONNECT_MIDI; }
static UINT8 status(COMMNG device) { (void)device; return 0xf0; }
static void block_boundary(COMMNG device) { (void)device; }

static void install_synth(NeiroPort *port, NeiroSynth *replacement) {
    neiro_synth_free(port->synth);
    port->synth = replacement;
    port->device = (_COMMNG){
        .connect = COMCONNECT_MIDI, .read = read_none, .write = send_byte,
        .writeretry = ready, .beginblocktranster = block_boundary, .endblocktranster = block_boundary,
        .lastwritesuccess = ready, .getstat = status, .msg = message, .release = release,
    };
}

#if NEIRO_PORT_EXTENDED
int neiro_port_configure_ex(NeiroPort *port, const NeiroBank *bank, unsigned rate,
                            unsigned profile, NeiroErrorInfo *info) {
    NeiroSynth *replacement = neiro_synth_create_ex(bank, rate, 256, info);
    if (!replacement) return 0;
    if (!neiro_synth_configure_ex(replacement, profile, 0, NULL, 0, info)) {
        neiro_synth_free(replacement);
        return 0;
    }
    install_synth(port, replacement);
    return 1;
}

void neiro_port_set_discard(NeiroPort *port, int discard) {
    if (port->discard == !!discard) return;
    sound_sync(); // Complete the previous interval with its original policy.
    port->discard = !!discard;
}
#endif

int neiro_port_configure(NeiroPort *port, const NeiroBank *bank, unsigned rate) {
#if NEIRO_PORT_EXTENDED
    return neiro_port_configure_ex(port, bank, rate, NEIRO_AUTO, NULL);
#else
    // Existing hosts can still run the basic UART check with a pre-0.4 binary.
    NeiroSynth *replacement = neiro_synth_create(bank, rate, 256);
    if (!replacement) return 0;
    install_synth(port, replacement);
    return 1;
#endif
}

void neiro_port_register(NeiroPort *port) {
    // NP2's sound_reset clears its callback list. Register once after each
    // reset, separately from opening or reopening the communications device.
    sound_streamregist(port, mix);
}

COMMNG neiro_port_open(NeiroPort *port) {
    if (!port->synth) return NULL; // Caller must return the host's no-device handle.
    port->device.connect = COMCONNECT_MIDI;
    return &port->device;
}

void neiro_port_dispose(NeiroPort *port) {
    port->device.connect = COMCONNECT_OFF;
    port->discard = 0;
    neiro_synth_free(port->synth);
    port->synth = NULL;
}
