// SPDX-License-Identifier: MIT
#pragma once
#include <compiler.h>
#include <commng.h>
#if __has_include(<NeiroCore.h>)
#include <NeiroCore.h>
#else
#include <NeiroKit/NeiroCore.h>
#endif

#if NEIRO_VERSION_MAJOR > 0 || NEIRO_VERSION_MINOR >= 4
#define NEIRO_PORT_EXTENDED 1
#else
#define NEIRO_PORT_EXTENDED 0
#endif

// The first field is also the address handed to NP2's COMMNG callbacks.
// Keep this object alive for the lifetime of the mixer, including resets.
typedef struct {
    _COMMNG device;
    NeiroSynth *synth;
    int discard;
} NeiroPort;

// All calls below belong on the emulation thread. Use one zero-initialized
// NeiroPort per MPU port. Configuration can fail without replacing a working port.
#if NEIRO_PORT_EXTENDED
int neiro_port_configure_ex(NeiroPort *port, const NeiroBank *bank, unsigned rate,
                            unsigned profile, NeiroErrorInfo *info);
// Only when the host already knows the upcoming MIDI contribution is unwanted.
void neiro_port_set_discard(NeiroPort *port, int discard);
#endif
int neiro_port_configure(NeiroPort *port, const NeiroBank *bank, unsigned rate);
void neiro_port_register(NeiroPort *port);
COMMNG neiro_port_open(NeiroPort *port);
void neiro_port_dispose(NeiroPort *port);
