// SPDX-License-Identifier: MIT
import NeiroCore

// The host fixture refuses any new engine allocations. Check the queue
// boundary and dirty parts directly, independently of the PCM oracle.
enum TuningChecks {
    static func run(_ handle: OpaquePointer) {
        let live = UnsafeMutablePointer<Live>(handle)
        let queue = live.pointee.schedule
        let synth = live.pointee.synth
        let ch = synth.pointee.channels
        let first = Event.sequence(100, 2, 0, 101, 0, 1, 64, 126)
        func cc(_ a: UInt8, _ b: UInt8 = 0) -> Event {
            Event(time: 100, route: 2, status: 0xb0, a: a, b: b)
        }
        var later = cc(6, 127)
        later.time += 1
        var port = cc(38)
        port.route += 1
        var group = cc(96)
        group.route += 2
        var channel = cc(97)
        channel.status += 1
        let barriers = [later, port, group, channel, cc(7), cc(64), cc(98), cc(99),
                        Event.sequence(100, 2, 0, 99, 1, 32, 16, 0),
                        Event.sequence(100, 2, 0, 0, 0, 0, 1),
                        Event(time: 100, route: 2, status: 0x90, a: 6, b: 100)]
        for stop in barriers {
            precondition(queue.pointee.count == 0)
            queue.pointee.push(cc(96))
            queue.pointee.push(cc(96))
            queue.pointee.push(cc(100, 2))
            queue.pointee.push(cc(6, 57))
            queue.pointee.push(cc(97))
            queue.pointee.push(stop)
            var changes = ControlChanges()
            precondition(queue.pointee.applyTuning(first, synth, &changes))
            precondition(ch.pointee.fine == 65 * 128 && ch.pointee.coarse == 56)
            precondition(ch.pointee.paramMSB == 0 && ch.pointee.paramLSB == 2)
            precondition(changes.pending == 1 && changes.fields[0] == ControlChanges.tuning)
            precondition(queue.pointee.count == 1)
            let left = queue.pointee.pending[queue.pointee.head]
            precondition(left.time == stop.time && left.route == stop.route && left.status == stop.status)
            precondition(left.a == stop.a && left.b == stop.b && left.trailing == stop.trailing)
            queue.pointee.pop()
        }
        // The XG wheel-to-amplitude assignment is independent of the
        // RPN. Exercise both XG ACs and both GS CCs, including a value
        // outside the run, to check the actual dispatch decision.
        let saved = ch.pointee
        for slot in 0..<4 {
            for cc in [6, 38, 1, 16, 64, 94] {
                ch.pointee.xgControls = XGControls()
                ch.pointee.gsControls = GSControls()
                if slot < 2 {
                    ch.pointee.xgControls.set(5, 32)
                    ch.pointee.xgControls.set(slot == 0 ? 24 : 31, cc)
                } else {
                    ch.pointee.gsControls.assign(slot == 2, cc)
                    ch.pointee.gsControls[4] = 23
                    ch.pointee.gsControls.refresh()
                }
                precondition(ch.pointee.hasPartControls)
                var result = ControlChanges()
                let canGroup = cc != 6 && cc != 38
                precondition(queue.pointee.applyTuning(first, synth, &result) == canGroup)
                precondition(result.pending == (canGroup ? 1 : 0))
            }
        }
        ch.pointee = saved
        ch.pointee.nrpn = true
        var changes = ControlChanges()
        precondition(!queue.pointee.applyTuning(first, synth, &changes))
        ch.pointee.nrpn = false
        ch.pointee.receive[.registered] = false
        precondition(queue.pointee.applyTuning(first, synth, &changes))
        precondition(changes.pending == 0 && ch.pointee.paramLSB == 2)
        ch.pointee.receive[.registered] = true
        // The selector and both Data Entry bytes must all respect the
        // channel's CC receive switch, even for a single destination.
        ch.pointee.receive[.controlChange] = false
        let old = ch.pointee.cc
        precondition(queue.pointee.applyTuning(first, synth, &changes))
        precondition(changes.pending == 0 && ch.pointee.paramLSB == 2)
        for i in [101, 100, 6, 38] { precondition(ch.pointee.cc[i] == old[i]) }
        ch.pointee.receive[.controlChange] = true
        queue.pointee.push(later)
        queue.pointee.push(cc(6, 22))
        precondition(!queue.pointee.applyTuning(first, synth, &changes))
        precondition(queue.pointee.count == 2 && changes.pending == 0)
        queue.pointee.pop()
        queue.pointee.pop()
        live.pointee.reset(queue.pointee.playing)
        print("Tuning controls retained \(barriers.count) barriers, receive switches and heap order")
    }
}
