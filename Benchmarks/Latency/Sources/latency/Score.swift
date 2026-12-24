// SPDX-License-Identifier: MIT
// Reference frames are prepared outside the audio callback, with one
// scalar Note On per key. The received UMP chord must match a reference
// exactly on both channels of the attack block and the following block.
import CoreMIDI
import Darwin
import Foundation
import NeiroKit

func require(_ condition: Bool, _ error: String) throws {
    if !condition { throw NeiroError.output(error) }
}

let warm = 12
let timeoutBlocks = 64

final class Score: Sendable {
    let frames, rate: Int
    var width: Int { frames * 2 }
    var slots: Int { (frames + 63) / 64 }
    var duration: Double { Double(frames) * 1e6 / Double(rate) }
    let bank: SoundFont
    let keys: [UInt8]
    enum Backing: String, Sendable { case varied, pan, volume }

    let held: Int
    let controls: Backing
    let refresh: Bool
    let words: [UInt32]
    let midi2: Bool
    var proto: MIDIProtocolID { midi2 ? ._2_0 : ._1_0 }
    let ticks: Double
    let micros: Double

    init(bank: SoundFont, rate: Int, frames: Int, keys count: Int,
         midi2: Bool, held: Int, refresh: Bool, controls: Backing = .varied) {
        self.rate = rate
        self.frames = frames
        self.bank = bank
        self.held = held
        self.controls = controls
        self.refresh = refresh
        self.midi2 = midi2
        var tb = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom > 0)
        let us = 0.001 * Double(tb.numer) / Double(tb.denom)
        micros = us
        ticks = 1_000_000 / us / Double(rate)
        var input = [UInt32]()
        let pitches = (0..<count).map { UInt8(39 + (30 + $0 * 7) % 53) }
        for k in pitches {
            if midi2 {
                let note = MIDI2NoteOn(0, 0, k, 0, 0, 0xe600)
                input += [note.word0, note.word1]
            } else {
                input.append(0x2090_0073 | (UInt32(k) << 8))
            }
        }
        keys = pitches
        words = input
    }

    func make() throws -> LiveInstrument {
        let live = try LiveInstrument(prepared: bank, sampleRate: Double(rate), polyphony: 1024,
                                      trimDefaultDelay: true, configuration: .init(profile: .xg))
        live.refreshesInputDuringRender = refresh
        try require(live.refreshesInputDuringRender == refresh, "Wrong input policy")
        return live
    }

    func packet<T>(_ stamp: UInt64, _ range: Range<Int>, _ action: (UnsafePointer<MIDIEventList>) -> T) -> T {
        let stride = midi2 ? 2 : 1
        var storage = MIDIEventList()
        let start = range.lowerBound * stride
        let count = range.count * stride
        precondition(count > 0 && words.count <= 60 && start + count <= words.count)
        return withUnsafeMutablePointer(to: &storage) { list in
            let first = MIDIEventListInit(list, proto)
            let last = words.withUnsafeBufferPointer {
                MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size, first, stamp,
                                 count, $0.baseAddress! + start)
            }
            precondition(list.pointee.numPackets == 1 && last.pointee.wordCount == count)
            return action(UnsafePointer(list))
        }
    }

    @inline(__always)
    func play(_ live: LiveInstrument, _ pcm: UnsafeMutablePointer<Float>, _ time: UInt64) {
        live.render(left: .init(start: pcm, count: frames), right: .init(start: pcm + frames, count: frames),
                    at: time)
    }

    // The host submits this setup during the idle handshake. The
    // receiving thread has no incoming packets until warm is signalled.
    func start(_ live: LiveInstrument) throws {
        live.panic()
        for body: [UInt8] in [[2, 1, 0, 0, 0], [2, 1, 0x20, 0, 0], [8, 1, 0x22, 32]] {
            try require(live.sendSystemExclusive([0xf0, 0x43, 0x10, 0x4c] + body + [0xf7]), "Setup refused")
        }
        if held == 0 { return }
        // Part 0 is the incoming chord. Keep its controls and the order of
        // every backing Note On unchanged for the three comparisons.
        for part: UInt8 in 0...8 {
            let status = 0xb0 | part
            let moving = controls == .varied && part == 1
            let pan: UInt8 = part == 0 || moving ? 64 : 8 + 12 * part
            let volume: UInt8
            if part == 0 { volume = 100 }
            else if moving { volume = 60 }
            else { volume = controls == .pan ? 28 : 16 + 3 * part }
            let brightness: UInt8 = controls == .varied && part >= 2 ? 28 + 8 * part : 64
            try require(live.send(status, 91, 0) && live.send(status, 93, 0) &&
                        live.send(status, 10, pan) && live.send(status, 7, volume) &&
                        live.send(status, 74, brightness) && live.send(status, 1, moving ? 96 : 0),
                        "Controller refused")
        }
        if controls == .varied { try require(live.send(0xe1, 0, 96), "Bend refused") }
        let range = held == 8 ? 56..<64 : 44..<76
        for k in range { try require(live.send(0x91, UInt8(k), 102), "Backing note refused") }
        if held >= 64 {
            for k: UInt8 in 44..<76 {
                for part in 2...(held / 32) {
                    try require(live.send(0x90 | UInt8(part), k, 102), "Backing note refused")
                }
            }
        }
    }

    func backing() throws -> [Float] {
        let live = try make()
        try start(live)
        var pcm = [Float](repeating: 0, count: width * timeoutBlocks)
        pcm.withUnsafeMutableBufferPointer { buffer in
            for i in 0..<timeoutBlocks { play(live, buffer.baseAddress! + i * width, 1) }
        }
        try require(live.overruns == 0 && pcm.allSatisfy(\.isFinite), "Invalid backing")
        if held > 0 {
            let active = pcm[(warm * width)..<((warm + 1) * width)]
            try require(active.contains { abs($0) > 0.00001 }, "The backing preset is silent after warmup")
        }
        return pcm
    }

    // A perfect match against a chord containing an inaudible key says
    // nothing about when that key arrived. At the first warm boundary,
    // omit each key once and check both channels before the next slot.
    // This runs before the MIDI client and audio engine are created.
    func indistinguishableKey(starting setup: (LiveInstrument) throws -> Void) throws -> UInt8? {
        let live = try make()
        let n = min(64, frames)
        func attack(omitting skip: UInt8?) throws -> [Float] {
            try setup(live)
            var pcm = [Float](repeating: 0, count: width)
            try pcm.withUnsafeMutableBufferPointer { buffer in
                for _ in 0..<warm { play(live, buffer.baseAddress!, 1) }
                for k in keys where k != skip {
                    try require(live.send(0x90, k, 115, at: 1), "Test key refused")
                }
                play(live, buffer.baseAddress!, 1)
            }
            try require(live.overruns == 0 && pcm.allSatisfy(\.isFinite), "Invalid test chord")
            return Array(pcm[..<n]) + pcm[frames..<(frames + n)]
        }
        let chord = try attack(omitting: nil)
        for key in keys {
            if try attack(omitting: key) == chord { return key }
        }
        return nil
    }

    struct Reference {
        var bits = [[UInt32]: Int]()
        var offsets = [Int]()
    }

    func reference(_ hitBlock: Int, backing: [Float]) throws -> Reference {
        try require((warm..<(timeoutBlocks - 1)).contains(hitBlock), "Reference time out of range")
        let live = try make()
        let pcm = UnsafeMutablePointer<Float>.allocate(capacity: width * 2)
        defer { pcm.deallocate() }
        var r = Reference()
        for slot in 0..<slots {
            let frame = slot * 64
            let stamp = UInt64(1) + UInt64((Double(frame) * ticks).rounded())
            for packets in [false, true] {
                try start(live)
                for i in 0..<hitBlock {
                    play(live, pcm, 1)
                    let ok = backing.withUnsafeBufferPointer {
                        memcmp(pcm, $0.baseAddress! + i * width, width * MemoryLayout<Float>.stride) == 0
                    }
                    try require(ok, "Backing not repeatable at \(i)")
                }
                if packets {
                    let n = packet(stamp, 0..<keys.count) { live.receiveTranslatingMIDI2($0, group: 0) }
                    try require(n == keys.count, "Reference packet refused")
                } else {
                    for k in keys { try require(live.send(0x90, k, 115, at: stamp), "Reference key refused") }
                }
                play(live, pcm, 1)
                play(live, pcm + width, 1 + UInt64((Double(frames) * ticks).rounded()))
                let key = UnsafeBufferPointer(start: pcm, count: width * 2).map(\.bitPattern)
                if packets {
                    try require(r.bits[key] == slot, "Scalar and packet outputs disagree")
                    continue
                }
                try require(r.bits[key] == nil, "Indistinguishable placements")
                r.bits[key] = slot
                var first = -1
                let base = hitBlock * width
                for i in 0..<(width * 2) {
                    try require(pcm[i].isFinite, "Nonfinite sample")
                    if i < frames && first < 0 &&
                        (pcm[i] != backing[base + i] || pcm[i + frames] != backing[base + i + frames]) {
                        first = i
                    }
                }
                try require(first >= frame && first < frame + 64,
                            "Need an audible attack in the first \(min(64, frames)) frames of bank 0, program 0")
                r.offsets.append(first)
            }
        }
        try require(live.overruns == 0 && r.bits.count == slots, "Unusable references")
        return r
    }
}
