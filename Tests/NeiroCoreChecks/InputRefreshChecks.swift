// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore
import Synchronization

// Publish immediately after a known synthesis block. This hook is present
// only in the single-threaded host executable built with NEIRO_ENGINE_TESTS.
enum InputRefreshChecks {
    static func run(_ bank: OpaquePointer) {
        var info = NeiroErrorInfo(), preset = NeiroPresetAddress()
        let ready = neiro_bank_prepare(bank, &preset, 1, 4096, &info)!
        defer { neiro_bank_free(ready) }
        neiro_live_set_input_refresh(nil, 1)
        precondition(neiro_live_input_refresh(nil) == 0)
        var checks = 0
        for rate in [44_100.0, 48_000, 96_000] {
            let ref = neiro_live_create(neiro_synth_create(ready, rate, 32)!, &preset, &info)!
            let live = neiro_live_create(neiro_synth_create(ready, rate, 32)!, &preset, &info)!
            defer {
                neiro_live_free(live)
                neiro_live_free(ref)
            }
            let variableLive = neiro_live_create(neiro_synth_create(ready, rate, 32)!, nil, &info)!
            defer { neiro_live_free(variableLive) }
            let state = UnsafeMutablePointer<Live>(live)
            let scale = state.pointee.framesPerTick
            func tick(_ frame: Int) -> UInt64 { 100_000 + UInt64((Double(frame) / scale).rounded()) }
            func post(_ p: OpaquePointer, _ time: UInt64) {
                let chord: [UInt8] = [0x91, 62, 99, 0x91, 69, 111, 0x91, 71, 80]
                precondition(neiro_live_send_channels(p, 1, chord, chord.count, time) != 0)
            }
            func play(_ p: OpaquePointer, _ count: Int, _ time: UInt64) -> [UInt32] {
                var out = [Float](repeating: .nan, count: 2 * count)
                neiro_live_render(p, &out, count, time)
                precondition(out.allSatisfy(\.isFinite))
                precondition(neiro_live_last_frames(p) == count)
                return out.map(\.bitPattern)
            }
            func prepare(_ p: OpaquePointer) {
                neiro_live_panic(p)
                precondition(neiro_live_send(p, 0, 0xfe, 0, 0, 0) == 1)
                precondition(neiro_live_send(p, 0, 0x90, 55, 110, 0) == 1)
                precondition(play(p, 256, 0).contains { $0 != 0 })
            }
            precondition(neiro_live_input_refresh(live) == 0)
            neiro_live_set_input_refresh(live, -1)
            precondition(neiro_live_input_refresh(live) == 1)
            Storage.rejectNextAllocation = true
            defer {
                precondition(Storage.rejectNextAllocation)
                Storage.rejectNextAllocation = false
                RenderStop.beforePoll = nil
            }

            // New notes can arrive before, at or after the next scheduled
            // change. Include a future off and two events on the same frame.
            for scheduled in [96, 192, 512, 709] {
                for frame in [0, 5, 63, 64, 65, 91, 96, 206, 511, 512, 781] {
                    for p in [ref, live] {
                        prepare(p)
                        precondition(neiro_live_send(p, 1, 0xb1, 120, 0, tick(scheduled)) == 1)
                        precondition(neiro_live_send(p, 0, 0xe0, 73, 72, tick(scheduled)) == 1)
                    }
                    post(ref, tick(max(64, frame)))
                    var injected = false
                    RenderStop.beforePoll = {
                        if !injected {
                            injected = true
                            post(live, frame == 0 ? 0 : tick(frame))
                        }
                    }
                    let actual = play(live, 512, tick(0))
                    RenderStop.beforePoll = nil
                    precondition(injected && actual == play(ref, 512, tick(0)))
                    let elapsed = scheduled < 512 ? 512 - scheduled : 768
                    precondition(Int(state.pointee.synth.pointee.sensing.elapsed.x) == elapsed)
                    precondition(play(live, 512, tick(512)) == play(ref, 512, tick(512)))
                    checks += 1
                }
            }

            // Leave just enough room for the entire batch, then one slot
            // too few. No part of the batch may overtake the limit.
            for left in [3, 2, 1] {
                for p in [live, ref] { prepare(p) }
                let fill = Array<[UInt8]>(repeating: [0xd2, 0], count: 1024 - left).flatMap { $0 }
                precondition(neiro_live_send_channels(live, 1, fill, fill.count, 0) == 1)
                var sent = false
                RenderStop.beforePoll = {
                    if !sent {
                        sent = true
                        post(live, 0)
                    }
                }
                let a = play(live, 512, 0)
                RenderStop.beforePoll = nil
                precondition(sent)
                let prefix = play(ref, 64, 0)
                if left == 3 { post(ref, 0) }
                precondition(a == prefix + play(ref, 448, 0))
                if left < 3 { post(ref, 0) }
                precondition(play(live, 512, 0) == play(ref, 512, 0))
                checks += 1
            }

            // Switching the option off during a callback takes effect
            // on the next one. Clamp at UInt64.max instead of wrapping.
            for p in [live, ref] { prepare(p) }
            var polls = 0
            RenderStop.beforePoll = {
                polls += 1
                if polls == 1 { neiro_live_set_input_refresh(live, 0) }
                if polls == 2 { post(live, 0) }
            }
            let last = play(live, 512, .max - 1)
            RenderStop.beforePoll = nil
            precondition(polls >= 2 && neiro_live_input_refresh(live) == 0)
            let first = play(ref, 128, 0)
            post(ref, 0)
            precondition(last == first + play(ref, 384, 0))
            neiro_live_set_input_refresh(live, 1)
            checks += 1

            // Arm a link with precisely one synthesis block left. An
            // Active Sensing byte on that boundary prevents disconnection.
            for p in [live, ref] {
                prepare(p)
                let s = UnsafeMutablePointer<Live>(p).pointee.synth
                let gs = Profile.isGS(s.pointee.modules[0].profile)
                let interval = Int((rate * (gs ? 0.420 : 0.300)).rounded(.up))
                precondition(s.pointee.sensing.elapsed.x == 256)
                s.pointee.sensing.move(interval - 256 - 64)
            }
            precondition(neiro_live_send(ref, 0, 0xfe, 0, 0, tick(64)) == 1)
            var renewed = false
            RenderStop.beforePoll = {
                if !renewed {
                    renewed = true
                    precondition(neiro_live_send(live, 0, 0xfe, 0, 0, 0) == 1)
                }
            }
            let connected = play(live, 512, tick(0))
            RenderStop.beforePoll = nil
            precondition(renewed && connected == play(ref, 512, tick(0)))
            precondition(state.pointee.synth.pointee.sensing.elapsed.x == 448)
            checks += 1

            // One maximum-length SysEx occupies 342 slots. Follow it
            // with a master mute. A snapshot too large for this render
            // must be left intact, including the mute behind it.
            let variable = UnsafeMutablePointer<Live>(variableLive)
            let payload = [UInt8(0xf0), 0x7d] + [UInt8](repeating: 0, count: 2047) + [0xf7]
            let mute: [UInt8] = [0xf0, 0x7f, 0x7f, 4, 1, 0, 0, 0xf7]
            neiro_live_set_input_refresh(variableLive, 1)
            for used in [681, 682] {
                prepare(variableLive)
                let old = variable.pointee.schedule.pointee.read
                let fill = Array<[UInt8]>(repeating: [0xd1, 0], count: used).flatMap { $0 }
                precondition(neiro_live_send_channels(variableLive, 0, fill, fill.count, 0) == 1)
                var muted = false
                RenderStop.beforePoll = {
                    if !muted {
                        muted = true
                        precondition(neiro_live_send_sysex(variableLive, 0, payload, payload.count, 0) == 1)
                        precondition(neiro_live_send_sysex(variableLive, 0, mute, mute.count, 0) == 1)
                    }
                }
                let out = play(variableLive, 512, 0)
                RenderStop.beforePoll = nil
                precondition(muted && out.prefix(128).contains { $0 != 0 })
                precondition(out.dropFirst(128).allSatisfy { $0 == 0 } == (used == 681))
                precondition(variable.pointee.schedule.pointee.read &- old == (used == 681 ? 1024 : 682))
                precondition(play(variableLive, 128, 0).allSatisfy { $0 == 0 })
                precondition(variable.pointee.schedule.pointee.read &- old == UInt64(used + 343))
                precondition(neiro_live_overruns(variableLive) == 0)
                checks += 1
            }

            // An unfinished reservation has no effect. A panic without
            // tickets must stop sounding notes and cancel scheduled ones.
            for p in [live, ref] { prepare(p) }
            let epoch = state.pointee.generation.load(ordering: .acquiring)
            let ticket = state.pointee.reserve(2)!
            state.pointee.publish(Event(order: ticket &+ 1, generation: epoch, status: 0x90, a: 55, b: 127))
            let previous = state.pointee.schedule.pointee.read
            precondition(play(live, 512, 0) == play(ref, 512, 0))
            precondition(state.pointee.schedule.pointee.read == previous)
            state.pointee.publish(Event(order: ticket, generation: epoch, status: 0x90, a: 51, b: 101))
            _ = play(live, 128, 0)
            precondition(state.pointee.schedule.pointee.read == previous &+ 2)
            for p in [live, ref] { prepare(p) }
            post(live, tick(109))
            RenderStop.beforePoll = { neiro_live_panic(live) }
            let ended = play(live, 512, tick(0))
            RenderStop.beforePoll = nil
            precondition(Array(ended.prefix(128)) == play(ref, 64, tick(0)))
            precondition(ended.dropFirst(128).allSatisfy { $0 == 0 })
            precondition(play(live, 512, tick(512)).allSatisfy { $0 == 0 })
            precondition(neiro_live_overruns(live) == 0)
            // A full inbox can prevent this snapshot from fitting in the
            // remaining slot budget. An epoch change still cancels old
            // notes immediately at this check. The next chord waits.
            for pending in [128, 700] {
                for overflow in [false, true] {
                    for p in [live, ref] { prepare(p) }
                    let old = state.pointee.schedule.pointee.read
                    let errors = neiro_live_overruns(live)
                    let pad = Array<[UInt8]>(repeating: [0xd2, 0], count: 1021).flatMap { $0 }
                    precondition(neiro_live_send_channels(live, 1, pad, pad.count, 0) == 1)
                    precondition(neiro_live_send(live, 0, 0x90, 60, 121, tick(pending)) == 1)
                    var fired = false
                    RenderStop.beforePoll = {
                        guard !fired else { return }
                        fired = true
                        post(live, 0)
                        if overflow {
                            let extra = pad + [0xd2, 0]
                            precondition(neiro_live_send_channels(live, 1, extra, extra.count, 0) == 0)
                        } else { neiro_live_panic(live) }
                        post(live, 0)
                    }
                    let audio = play(live, 512, tick(0))
                    RenderStop.beforePoll = nil
                    precondition(fired && state.pointee.schedule.pointee.read &- old == 1022)
                    precondition(neiro_live_overruns(live) == errors + (overflow ? 1 : 0))
                    precondition(Array(audio.prefix(128)) == play(ref, 64, tick(0)))
                    precondition(audio.dropFirst(128).allSatisfy { $0 == 0 })
                    neiro_live_panic(ref)
                    post(ref, 0)
                    let next = play(live, 512, tick(512))
                    precondition(next.contains { $0 != 0 } && next == play(ref, 512, tick(512)))
                    precondition(state.pointee.schedule.pointee.read &- old == 1028)
                    checks += 1
                }
            }

            neiro_live_set_input_refresh(live, 0)
            precondition(neiro_live_input_refresh(live) == 0)
            checks += 2
        }
        print("Verified \(checks) in-buffer input sequences")
    }
}
