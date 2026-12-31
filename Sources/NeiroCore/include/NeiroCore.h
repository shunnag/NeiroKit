// SPDX-License-Identifier: MIT
#ifndef NEIRO_CORE_H
#define NEIRO_CORE_H

#include <stddef.h>
#include <stdint.h>

/* Compile-time header version. Link a matching or newer compatible binary. */
#define NEIRO_VERSION_MAJOR 0
#define NEIRO_VERSION_MINOR 64
#define NEIRO_VERSION_PATCH 0

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NeiroBank NeiroBank;
typedef struct NeiroSynth NeiroSynth;
typedef struct NeiroLive NeiroLive;

/* Also checked transitively by Scripts/check-realtime.sh. */
#if defined(__has_attribute)
#  if __has_attribute(nonblocking)
#    define NEIRO_REALTIME __attribute__((nonblocking))
#  endif
#endif
#ifndef NEIRO_REALTIME
#  define NEIRO_REALTIME
#endif

typedef struct {
    uint16_t bank, program;
} NeiroPresetAddress;

typedef struct {
    NeiroPresetAddress source, destination;
} NeiroPresetImport;

typedef struct {
    uint8_t source, destination;
} NeiroKeyMapping;

/* Stable diagnostic codes for localization. Extended calls replace the optional
 * report on both success and failure. The message is for diagnostics only. */
typedef enum NeiroErrorCode {
    NEIRO_OK = 0,
    NEIRO_ERROR_ARGUMENT = 1,
    NEIRO_ERROR_IO = 2,
    NEIRO_ERROR_NOT_SF2 = 3,
    NEIRO_ERROR_UNSUPPORTED = 4,
    NEIRO_ERROR_CORRUPT = 5,
    NEIRO_ERROR_OUT_OF_MEMORY = 6,
    NEIRO_ERROR_PROFILE = 7,
    NEIRO_ERROR_DEVICE = 8,
    NEIRO_ERROR_RULE = 9,
    NEIRO_ERROR_DUPLICATE_RULE = 10,
    NEIRO_ERROR_MISSING_PRESET = 11,
    NEIRO_ERROR_INTERNAL = 12
} NeiroErrorCode;

typedef struct {
    NeiroErrorCode code;
    size_t rule_index; /* Zero-based index in the input array, or SIZE_MAX. */
    char message[256]; /* NUL-terminated. No memory to free. */
} NeiroErrorInfo;

enum NeiroBankStorage {
    NEIRO_BANK_MAPPED = 0,
    NEIRO_BANK_COPY = 1
};

/* Profile numbers are stable and may be persisted. New values are appended.
 * AUTO starts with a plain SF2 and follows mode changes on the wire. SC55
 * models the original unit's fallback, SC55_MAP selects the later map. */
enum NeiroProfile {
    NEIRO_AUTO = 0, NEIRO_GM = 1, NEIRO_SC55 = 2, NEIRO_SC55_MAP = 3,
    NEIRO_SC88 = 4, NEIRO_SC88_PRO = 5, NEIRO_XG = 6,
    /* SF2 approximation of MT-32 and the LA section of CM-32L/CM-64.
     * Parts 1..8 and rhythm occupy zero-based slots 1..9 on each port.
     * Initial receive channels are 2..10. No ROM or timbre upload support. */
    NEIRO_MT32 = 7,
    /* XGlite voice lists (339 / 458), plus GM base programs and the
     * corresponding drum and SFX kits. Both use the same receiver. */
    NEIRO_XG_LITE = 8, NEIRO_XG_LITE_EXTENDED = 9,
    /* GM2 tone selection. CC0 = 121 for instruments and 120 for drum kits.
     * Check bank (CC0 << 7) | CC32 and verified SF2 aliases before
     * falling back to the same GM program. Use neiro_synth_note_target
     * for key-dependent GM2 percussion substitutions. */
    NEIRO_GM2 = 10
};
enum NeiroToneKind {
    NEIRO_MELODIC, NEIRO_DRUM, NEIRO_SFX, NEIRO_SFX_KIT,
    /* XG VL addresses only. MSB 97 permits a basic melodic substitute.
     * MSB 81 or 33 requires a VL preset or rule by default. */
    NEIRO_VL = 4,
    /* Monophonic XG SG melody, MSB 82 and LSB 0. Needs a packed
     * preset or mapping rule. Honors SG Part Assign. No lyrics. */
    NEIRO_SG = 5
};
enum NeiroResolution {
    NEIRO_EXACT, NEIRO_RULE, NEIRO_ALIAS, NEIRO_FALLBACK, NEIRO_RETAINED, NEIRO_SILENT, NEIRO_DIRECT
};
/* Additional cause for substitutions, including a fallback that eventually
 * resolved through a user rule. Zero for an ordinary selection. */
enum NeiroSubstitutionReason {
    NEIRO_NO_SUBSTITUTION, NEIRO_UNKNOWN_PROGRAM, NEIRO_UNKNOWN_BANK, NEIRO_MISSING_PRESET,
    NEIRO_CONFLICTING_PRESET, NEIRO_UNUSED_MSB, NEIRO_DRUM_BANK
};

/* Match an effective map, kind, variation and program (all zero-based).
 * Variation is GS CC0 or XG/GM2 CC32, zero for kits, SG, GM1 and MT-32. The MT-32
 * rhythm address is drum program 0, in CM-32L key order. A silent rule mutes that
 * address. Otherwise bank/preset is an exact address in the loaded SF2. */
typedef struct {
    uint8_t map, kind, variation, program;
    uint16_t bank, preset;
    uint8_t silent;
} NeiroMappingRule;

/* Last request, after a Program Change or explicit selection. When an
 * undefined request was ignored, bank/preset is still the sounding patch.
 * Always check has_preset before reading the SF2 fields. */
typedef struct {
    uint8_t map, kind, msb, lsb, program, resolution;
    uint16_t bank, preset;
    uint8_t has_preset, reason;
} NeiroSelection;

typedef struct {
    uint16_t bank, preset;
    uint8_t key, velocity;
} NeiroNoteTarget;

/* Opens a local, uncompressed SF2. The sample pool is mapped read-only.
 * Keep the file unmodified while any bank or synth using it exists.
 * On failure, returns NULL and optionally writes a NUL-terminated message. */
NeiroBank *neiro_bank_open(const char *path, char *error, size_t capacity);
/* A copy uses RAM proportional to file size. It needs the original only during
 * the call. Mapping requires the file to remain unchanged. Both modes are
 * synchronous. Do not use these functions on an audio callback. */
NeiroBank *neiro_bank_open_ex(const char *path, unsigned storage, NeiroErrorInfo *error);
/* Reads the entire regular file from byte 0. Never closes or seeks the caller's
 * descriptor. The caller may close it as soon as the function returns. */
NeiroBank *neiro_bank_open_fd(int fd, unsigned storage, NeiroErrorInfo *error);
/* Copies the full SF2 buffer. The caller retains ownership of bytes. */
NeiroBank *neiro_bank_open_memory(const void *bytes, size_t length, NeiroErrorInfo *error);
/* Exact Float32 PCM bytes for neiro_bank_prepare with this selection.
 * Run at load time. Allocates temporary metadata but reads no sample data.
 * Excludes metadata, any existing banks and synth memory. Count is 1..65536.
 * Returns zero on error. Does not reserve memory for later preparation. */
size_t neiro_bank_required_sample_bytes(const NeiroBank *source, const NeiroPresetAddress *presets,
                                        size_t count, NeiroErrorInfo *error);
/* Before live playback, decode only the requested presets into a new bank.
 * Identical addresses and overlapping sample ranges share storage. Source may
 * be released after the call. The byte limit applies to Float32 PCM, excluding
 * metadata and synth working memory. Exceeding it reports OUT_OF_MEMORY.
 * count is 1..65536. The prepared bank also works with ordinary synths. */
NeiroBank *neiro_bank_prepare(const NeiroBank *source, const NeiroPresetAddress *presets,
                              size_t count, size_t max_sample_bytes, NeiroErrorInfo *error);
/* Copy selected donor addresses into a new bank. The donor wins at each
 * selected address. Other base presets are retained. Both source handles
 * may be freed afterwards. A mapped base file must still remain unchanged.
 * The limit covers total retained decoded PCM, including prior imports.
 * Run at load time. The result is live-ready only if the base was prepared.
 * Prepare the result again to keep just the presets needed for a performance. */
NeiroBank *neiro_bank_import_presets(const NeiroBank *base, const NeiroBank *donor,
                                     const NeiroPresetAddress *presets, size_t count,
                                     size_t max_sample_bytes, NeiroErrorInfo *error);
/* Import at explicit SF2 destinations. An input can supply several slots
 * with shared samples. A destination must name only one source in a call.
 * The same ownership and total PCM limit as neiro_bank_import_presets apply.
 * count is 1..65536. Source and destination use zero-based SF2 numbers. */
NeiroBank *neiro_bank_import_mapped_presets(const NeiroBank *base, const NeiroBank *donor,
                                            const NeiroPresetImport *presets, size_t count,
                                            size_t max_sample_bytes, NeiroErrorInfo *error);
/* Replace only the key/velocity ranges covered by the donor. Each existing
 * slot keeps its name. NULL and key_count 0 use the full donor ranges.
 * Otherwise supply 1..128 pairs of MIDI keys (0..127). Every selected donor
 * must cover each source key. Moved keys keep the source pitch. Each target
 * key can have only one source per call. As with mapped imports, call on a
 * loading thread. Only the selected samples are decoded. */
NeiroBank *neiro_bank_overlay_presets(const NeiroBank *base, const NeiroBank *donor,
                                      const NeiroPresetImport *presets, size_t count,
                                      const NeiroKeyMapping *keys, size_t key_count,
                                      size_t max_sample_bytes, NeiroErrorInfo *error);
/* All retained Float32 PCM, including imports into an unprepared bank. */
size_t neiro_bank_decoded_bytes(const NeiroBank *bank);
/* Size of a fully prepared PCM pool. Zero if any SF2 file pool is retained. */
size_t neiro_bank_prepared_bytes(const NeiroBank *bank);
void neiro_bank_free(NeiroBank *bank);
const char *neiro_bank_name(const NeiroBank *bank);
unsigned neiro_bank_bit_depth(const NeiroBank *bank);
size_t neiro_bank_preset_count(const NeiroBank *bank);
/* Pointers to names remain valid until neiro_bank_free. NULL for invalid index. */
const char *neiro_bank_preset(const NeiroBank *bank, size_t index,
                              uint16_t *number, uint16_t *program);
/* 1 if the exact SF2 preset has a layer matching this key (0..127) and
 * Note On velocity (1..127). Pass -1 for either to match any valid value.
 * Ignores MIDI mappings and fallback. No samples are read or played. */
int neiro_bank_has_region(const NeiroBank *bank, uint16_t number, uint16_t program,
                          int key, int velocity);

/* Synths retain their bank. Serialize every call per synth, including queries,
 * gain changes and destruction. Independent synths can share the same bank on
 * different threads. A NULL synth is always safe: void calls do nothing, and
 * functions returning a number report zero. Output is stereo.
 * Sample rate 8000..384000 Hz, polyphony 1..1024 sample voices. */
NeiroSynth *neiro_synth_create(const NeiroBank *bank, double rate, unsigned polyphony);
NeiroSynth *neiro_synth_create_ex(const NeiroBank *bank, double rate, unsigned polyphony,
                                  NeiroErrorInfo *error);
void neiro_synth_free(NeiroSynth *synth);
void neiro_synth_reset(NeiroSynth *synth);
/* Prepare before streaming. Copies all rules, validates their destinations,
 * then resets. Returns 0 without modifying the synth on failure. Device
 * number 0..15 corresponds to device bytes 10h..1Fh for GS DT1 and XG
 * parameter changes, 00h..0Fh for XG bulk dumps.
 * Resets keep the chosen profile, device number, rules and host gain. */
int neiro_synth_configure(NeiroSynth *synth, unsigned profile, unsigned device,
                          const NeiroMappingRule *rules, size_t count);
int neiro_synth_configure_ex(NeiroSynth *synth, unsigned profile, unsigned device,
                             const NeiroMappingRule *rules, size_t count, NeiroErrorInfo *error);
/* With this option, a missing MSB 81 or factory MSB 33 VL tone can
 * use an approximate GM program. Internal slots need a preset reference.
 * Custom tones cannot be inferred from their program numbers.
 * Rules and dedicated VL presets take precedence. The two older configure
 * functions select zero options. Resets retain the current options. */
enum NeiroMIDIOption {
    NEIRO_VL_GM_FALLBACK = 1u << 0,
    /* Use outer layers beyond a pitched preset's key range. */
    NEIRO_EXTEND_MELODIC_RANGE = 1u << 1,
    /* Start each full XG VL part with pressure assigned to the breath
     * source at +63. Subsequent part edits and system settings apply. */
    NEIRO_VL_BREATH_PRESSURE = 1u << 2
};
/* Like configure_ex. Unknown option bits fail without changing the synth. */
int neiro_synth_configure_options(NeiroSynth *synth, unsigned profile, unsigned device,
                                 const NeiroMappingRule *rules, size_t count, unsigned options,
                                 NeiroErrorInfo *error);
int neiro_synth_selection(const NeiroSynth *synth, unsigned part, NeiroSelection *out);
/* Read-only lookup on a destination part (0..31), after MIDI routing.
 * Returns 1 if a layer matches key 0..127 and velocity 1..127 after kit
 * mapping and part velocity edits. Ignores gain, pedals and voice limits.
 * The result contains SF2 lookup values before layer-specific generators.
 * When a melodic range is extended the lookup key can differ from pitch. */
int neiro_synth_note_target(const NeiroSynth *synth, unsigned part, unsigned key,
                            unsigned velocity, NeiroNoteTarget *out);
/* Off the audio thread, use a dedicated configured synth and one zeroed
 * byte per preset in neiro_bank_preset() order. First pass NULL,0 to mark
 * initial selections and mapping targets. Then feed each port's bytes
 * in playback order. This advances MIDI state and marks selected presets
 * and per-note substitutions with 1. Returns 0 on invalid arguments. */
int neiro_synth_scan_presets(NeiroSynth *synth, unsigned port, const uint8_t *bytes,
                             size_t count, uint8_t *marks, size_t capacity);
/* Host gain is linear, clamped to 0..16, and initially 0.5. Resets preserve
 * this value. The host should limit the final mix when converting to PCM16. */
void neiro_synth_set_gain(NeiroSynth *synth, float gain);
size_t neiro_synth_active_voices(const NeiroSynth *synth);

/* Portable, versioned state for MIDI inputs and synth parameters. Excludes
 * sounding voices, effect tails, SoundFont data, paths and host configuration.
 * Query the current size before each save. Extended MIDI settings may
 * increase it. Save returns bytes written (0 on failure). Pass exactly
 * that size to restore.
 * Restore returns 1 on success, otherwise 0 with the synth unchanged. It
 * resolves tones with the destination bank and mapping. These operations may
 * allocate temporary storage and must run outside the audio callback. */
size_t neiro_synth_snapshot_size(const NeiroSynth *synth);
size_t neiro_synth_snapshot(const NeiroSynth *synth, void *buffer, size_t capacity);
int neiro_synth_restore(NeiroSynth *synth, const void *buffer, size_t size);

/* Stream MIDI 1.0 bytes including running status, real-time bytes and SysEx.
 * Calls need not coincide with message boundaries. Render up to the event time
 * before writing. The unqualified calls write port A. Each port (0/1) has
 * independent parser state. Direct part indices are A:0..15 and B:16..31.
 * Active Sensing (FE) arms just the receiving port. A gap over 300 ms
 * (420 ms in GS) silences its parts and resets their controllers. Time
 * advances with audio frames. A new FE is required after disconnect.
 * System Reset (FF) resets both parsers outside the XGlite profiles.
 * Outside dual mode, GM On and GS Reset also affect parts on both ports. */
void neiro_synth_write(NeiroSynth *synth, uint8_t byte);
void neiro_synth_send(NeiroSynth *synth, const uint8_t *bytes, size_t count);
void neiro_synth_write_port(NeiroSynth *synth, unsigned port, uint8_t byte);
void neiro_synth_send_port(NeiroSynth *synth, unsigned port, const uint8_t *bytes, size_t count);

/* Apply a complete host-generated MIDI 1.0 channel message immediately.
 * Status includes the channel (80..EF hex). Data bytes must be 0..127.
 * Use zero for data2 on Program Change and Channel Pressure.
 * Returns 1 for a well-formed message, even if no part receives it.
 * Does not touch either byte parser or renew the Active Sensing timer.
 * Serialize with other calls on this synth. For data from the monitored
 * device, use the byte stream functions above. */
int neiro_synth_send_channel(NeiroSynth *synth, unsigned port, uint8_t status,
                             uint8_t data1, uint8_t data2);

int neiro_synth_select(NeiroSynth *synth, unsigned channel, unsigned bank, unsigned program);
void neiro_synth_release_notes(NeiroSynth *synth);

/* Move by output frames without reading samples or producing PCM. Preserves
 * note timing, envelopes and pitch modulation. Drops filter and effect history,
 * fading surviving voices back in over 2 ms. Zero frames has no effect. */
void neiro_synth_advance(NeiroSynth *synth, size_t frames);

/* Render replaces samples. Mix adds to an initialized destination. Interleaved
 * stereo buffers hold 2 * frames samples in LR order. For planar stereo supply
 * two non-overlapping buffers of frames samples each. Float output preserves
 * headroom and may exceed +/-1. No heap allocations, but samples may fault in
 * from the mapped file. Render ahead, outside the hardware audio callback.
 * A null destination (including either missing plane) leaves time unchanged. */
void neiro_synth_render(NeiroSynth *synth, float *interleaved, size_t frames);
void neiro_synth_render_planar(NeiroSynth *synth, float *left, float *right, size_t frames);
void neiro_synth_mix_f32(NeiroSynth *synth, float *interleaved, size_t frames);
void neiro_synth_mix_planar(NeiroSynth *synth, float *left, float *right, size_t frames);
/* Add round(sample * 32768) per channel. NaN contributes zero. Overflow and
 * signed infinities saturate at INT32 limits. The host performs PCM16 clipping.
 * One full-scale mono voice at centered pan, unity controls and gain g has
 * nominal peak g / sqrt(2) per channel (-9.03 dBFS at the default gain 0.5). */
void neiro_synth_mix_i32(NeiroSynth *synth, int32_t *interleaved, size_t frames);

/* Live performance with one render thread and concurrent MIDI senders.
 * On success, transfers exclusive ownership of synth to the live instrument.
 * On failure synth remains with the caller, unmodified. Requires a synth built
 * from neiro_bank_prepare. Resets at startup. Pass NULL for the configured MIDI
 * profile or fix one preset on every channel in AUTO (Program Change ignored).
 * Create, retain and release outside the render and MIDI callbacks. */
NeiroLive *neiro_live_create(NeiroSynth *synth, const NeiroPresetAddress *fixed_preset,
                             NeiroErrorInfo *error);
enum NeiroLiveOptions {
    /* Skip the common initial silence only if the earliest volume delay
     * equals the SF2 minimum normal delay (-12000 timecents, 1/1024 s).
     * Keep relative layer timing, longer intentional delays and attacks. */
    NEIRO_LIVE_TRIM_DEFAULT_DELAY = 1
};
NeiroLive *neiro_live_create_ex(NeiroSynth *synth, const NeiroPresetAddress *fixed_preset,
                                unsigned options, NeiroErrorInfo *error);
NeiroLive *neiro_live_retain(NeiroLive *live) NEIRO_REALTIME;
void neiro_live_free(NeiroLive *live);

/* One complete MIDI 1.0 channel voice message on port 0 or 1. Use data2=0
 * for Program Change and Channel Pressure. Active Sensing (FE), Clock
 * (F8) and FA..FC use data1=data2=0. Only FE arms the input timeout.
 * host_time uses mach_absolute_time
 * ticks, or 0 for the next input check. Returns 0 for invalid input or overflow.
 * On overflow pending notes are silenced to avoid a lost Note Off. */
int neiro_live_send(NeiroLive *live, unsigned port, uint8_t status, uint8_t data1,
                    uint8_t data2, uint64_t host_time) NEIRO_REALTIME;
/* One indivisible batch of 1..1024 MIDI 1.0 channel voice messages
 * on a single port at one host time. Include every status byte, 80..EF.
 * Cn and Dn use one data byte. Other messages use two. No running status
 * or system bytes. count is a byte count. The bytes are copied before
 * return. Returns 1 on success, 0 on invalid input (no effect) or queue
 * overflow (drops the entire batch and triggers one panic). */
int neiro_live_send_channels(NeiroLive *live, unsigned port, const uint8_t *bytes,
                             size_t count, uint64_t host_time) NEIRO_REALTIME;
/* One complete F0 ... F7 message (1..2048 seven-bit payload bytes).
 * Copied synchronously. Uses one queue entry per six payload bytes, all
 * or none. Returns 0 for a fixed preset, invalid framing or overflow. */
int neiro_live_send_sysex(NeiroLive *live, unsigned port, const uint8_t *bytes,
                          size_t count, uint64_t host_time) NEIRO_REALTIME;
/* Opt in to checking for newly queued MIDI while producing a host buffer
 * longer than 64 frames. The default is to take one snapshot on entry.
 * Only frames still to be rendered can change. Input checks do not wait
 * for a sender or increase the 1,024-slot consumption limit per callback.
 * Settings apply at the start of the next render. */
void neiro_live_set_input_refresh(NeiroLive *live, int enabled) NEIRO_REALTIME;
int neiro_live_input_refresh(const NeiroLive *live) NEIRO_REALTIME;

/* Discard pending events, notes and tails at the next input check.
 * New messages can be sent immediately after panic. */
void neiro_live_panic(NeiroLive *live) NEIRO_REALTIME;
uint64_t neiro_live_overruns(const NeiroLive *live) NEIRO_REALTIME;
/* Last nonempty render quantum, zero before rendering. This is the host's
 * actual request size, not a device latency or end-to-end measurement. */
size_t neiro_live_last_frames(const NeiroLive *live) NEIRO_REALTIME;
/* Replace Float32 stereo output. host_time is the first frame's host clock
 * timestamp. Late events play immediately. Pass 0 to play all events without
 * scheduling. A single caller drives either layout. No lookahead or clipping. */
void neiro_live_render(NeiroLive *live, float *interleaved, size_t frames, uint64_t host_time) NEIRO_REALTIME;
void neiro_live_render_planar(NeiroLive *live, float *left, float *right, size_t frames,
                              uint64_t host_time) NEIRO_REALTIME;

#ifdef __cplusplus
}
#endif
#endif
