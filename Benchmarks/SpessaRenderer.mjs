#!/usr/bin/env node
// SPDX-License-Identifier: MIT
// Standalone dry reference for Scripts/compare-sf2.sh --peer.
// Copy this file next to a local installation of spessasynth_core 4.4.16.
// NeiroKit and its clients do not require Node.js or this reference.
import { closeSync, fstatSync, openSync, readFileSync, readSync, writeSync } from "node:fs"
import { endianness } from "node:os"
import { SoundBankLoader, SpessaLog, SpessaSynthProcessor } from "spessasynth_core"

const [bank, events, destination] = process.argv.slice(2)
if (process.argv.length !== 5 || endianness() !== "LE") {
    throw Error("Expected: SpessaRenderer.mjs bank.sf2 timeline.txt output.raw on a little-endian machine")
}

function readBank(path) {
    const fd = openSync(path, "r")
    try {
        // Some SF2 files exceed Node's single readFileSync limit.
        const size = fstatSync(fd).size
        if (size < 12 || size > 0xffffffff + 8) throw Error("Invalid RIFF size")
        const data = new ArrayBuffer(size)
        let offset = 0
        while (offset < size) {
            const length = Math.min(16 * 1024 * 1024, size - offset)
            const bytes = readSync(fd, new Uint8Array(data, offset, length), 0, length, null)
            if (!bytes) throw Error("Truncated bank")
            offset += bytes
        }
        return SoundBankLoader.fromArrayBuffer(data)
    } finally {
        closeSync(fd)
    }
}

const maxBlock = 64
SpessaLog.setLogLevel(false, false, false)
const synth = new SpessaSynthProcessor(48000, {
    maxBufferSize: maxBlock, effectsEnabled: false, eventsEnabled: false
})
await synth.ready
synth.soundBankManager.addSoundBank(readBank(bank), "reference")
synth.setSystemParameter("voiceCap", 256)
const lines = readFileSync(events, "utf8").trim().split(/\r?\n/)
// The targeted sweep uses GS-style bank MSB selection for variations.
const variation = lines.some(line => /^\d+ 176 0 [1-9]\d*$/.test(line))
synth.reset(variation ? "gs" : "gm")
const selected = new Uint8Array(16)
const programs = new Uint8Array(16)

const left = new Float32Array(maxBlock)
const right = new Float32Array(maxBlock)
const stereo = new Float32Array(2 * maxBlock)
const buffer = Buffer.from(stereo.buffer)
const out = openSync(destination, "wx", 0o600)
try {
    let frame = 0
    for (const [index, line] of lines.entries()) {
        if (!/^\d+ \d+ \d+ \d+$/.test(line)) throw Error("Invalid timeline row")
        const [end, status, a, b] = line.split(" ").map(Number)
        const last = index === lines.length - 1
        if (end < frame || end > 128 * 76800 || a > 127 || b > 127 ||
            (last ? status !== 0 || a || b : status < 0x80 || status > 0xef)) {
            throw Error("Invalid event at line " + (index + 1))
        }
        while (frame < end) {
            const n = Math.min(end - frame, maxBlock)
            left.fill(0)
            right.fill(0)
            synth.process(left, right, 0, n)
            for (let i = 0; i < n; i++) {
                if (!Number.isFinite(left[i]) || !Number.isFinite(right[i])) throw Error("Nonfinite output")
                stereo[2 * i] = left[i]
                stereo[2 * i + 1] = right[i]
            }
            const bytes = n * 8
            let pos = 0
            while (pos < bytes) {
                const written = writeSync(out, buffer, pos, bytes - pos)
                if (!written) throw Error("Cannot write PCM")
                pos += written
            }
            frame += n
        }
        if (!last) {
            const ch = status & 15
            const kind = status & 0xf0
            if (kind === 0xb0 && a === 0) selected[ch] = b
            if (kind === 0xc0) programs[ch] = a
            if (kind === 0x90 && b) {
                const preset = synth.midiChannels[ch].preset
                const expected = ch === 9 ? 128 : selected[ch]
                const actual = preset?.isGMGSDrum ? 128 : preset?.bankMSB
                if (actual !== expected || preset?.program !== programs[ch]) {
                    throw Error("The renderer substituted a different preset for " + expected + ":" + programs[ch])
                }
            }
            const short = (status & 0xe0) === 0xc0
            synth.processMessage(short ? Uint8Array.of(status, a) : Uint8Array.of(status, a, b))
        }
    }
} finally {
    closeSync(out)
}
