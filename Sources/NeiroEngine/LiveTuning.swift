// SPDX-License-Identifier: MIT

extension ControlChanges {
    // Some custom routes read controllers such as Bank Select that are
    // stored immediately but do not refresh held voices until another
    // message triggers a full update. An RPN must observe those values.
    static let latched: UInt8 = 64
    static let tuning = pitch | latched
}

extension Modulator {
    // Pitch wheel sensitivity can be a source or an amount source.
    // Also guard banks using selector or data bytes as custom sources
    // despite SF2 2.04 §8.2.1. Check imported instruments at load time too.
    var usesTuningData: Bool {
        func depends(_ op: UInt16) -> Bool {
            switch op & 255 {
            case 16, 0x86, 0xa6, 0xe0, 0xe1, 0xe4, 0xe5: true
            default: false
            }
        }
        return depends(source) || depends(amountSource)
    }
}

@inline(__always)
private func tuningController(_ number: Int) -> Bool {
    switch number {
    case 6, 38, 96, 97, 100, 101: true
    default: false
    }
}

private extension Channel {
    var routesTuningControllers: Bool {
        // A wheel, pressure or pedal assignment can remain active while
        // tuning. Only aliases of the CCs in this run can change the
        // modulation between edits. Voice.update still applies all the
        // part's modulation when it computes the final pitch.
        if xgControls.changed && (tuningController(xgControls.ac1) || tuningController(xgControls.ac2)) {
            return true
        }
        return gsControls.changed && (tuningController(gsControls.firstCC) || tuningController(gsControls.secondCC))
    }
}

private extension Event {
    func continuesTuning(_ first: Event) -> Bool {
        guard status == first.status, time == first.time, route == first.route else { return false }
        return tuningController(Int(a))
    }

    @inline(__always)
    func applyTuning(_ synth: Instrument, _ changes: inout ControlChanges, _ part: Int?) {
        @inline(__always)
        func send(_ control: UInt8, _ value: UInt8) {
            if let part {
                synth.pointee.controllers(part, Int(control), Int(value), &changes)
            } else {
                synth.pointee.message(port, Int(status), Int(control), Int(value), &changes)
            }
        }
        send(a, b)
        if trailing != 0 {
            // Only a MIDI 2.0 Registered Controller can be packed here.
            // Its second selector and both Data Entry bytes stay in order.
            finishSequence(fixed: false) { _, control, value in send(control, value) }
        }
    }
}

extension Schedule {
    // The caller has popped the first CC and flushed preceding controls.
    // Walk only contiguous FIFO entries at this exact timestamp. Retain
    // every MIDI operation (including increments, nulls and receive filters)
    // and postpone only the traversal of sounding voices until the last one.
    mutating func applyTuning(_ first: Event, _ synth: Instrument, _ changes: inout ControlChanges) -> Bool {
        guard ordered, tuningController(Int(first.a)),
              first.trailing != 0 || (count > 0 && pending[head].continuesTuning(first)) else { return false }
        guard !synth.pointee.bank.layout.usesTuningData,
              !synth.pointee.modules[0].effects.insertion.controlled else { return false }
        var targets = synth.pointee.receivers[(first.port << 4) | Int(first.status & 15)]
        var single: Int?
        let onePart = targets.nonzeroBitCount == 1
        while targets != 0 {
            let part = targets.trailingZeroBitCount
            let ch = synth.pointee.channels + part
            if ch.pointee.nrpn || ch.pointee.vlControls.changed || ch.pointee.routesTuningControllers {
                return false
            }
            // RPN edits do not change the receiver map or these switches.
            // MT-32 also filters individual data bytes. Use normal dispatch
            // for it, for multiple parts and for a closed receive switch.
            if onePart && synth.pointee.mode(part) != Profile.mt32 &&
                ch.pointee.receive[.controlChange] && ch.pointee.receive[.registered] {
                single = part
            }
            targets &= targets &- 1
        }
        first.applyTuning(synth, &changes, single)
        while count != 0 {
            let next = pending[head]
            guard next.continuesTuning(first) else { break }
            pop()
            next.applyTuning(synth, &changes, single)
        }
        return true
    }
}
