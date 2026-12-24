// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Darwin
import Dispatch
import Foundation
import NeiroKit

struct Trial {
    let phase, slot, first: Int
    let sendError, midi, submit, render, cpu, heldCPU, onset, ready: Double
}

struct Pass {
    var trials: [Trial] = []
    var active = 0, gaps = 0, late = 0, cpuLate = 0
}

enum DeviceRun {
    // Cover the block once for each policy. Separate even and odd
    // slots so that the two passes can reverse the order of policies.
    static func phase(_ index: Int, _ pairs: Int, _ parity: Int) -> Int {
        let step = pairs.isMultiple(of: 73) ? 71 : 73
        return (index * step % pairs) * 2 + parity
    }

    static func play(_ s: Score, output: Output, client: MIDIClientRef,
                     count: Int, parity: Int, backing: [Float],
                     references: inout [Int: Score.Reference]) throws -> Pass {
        let x = try Probe(s, backing: backing)
        let engine = AVAudioEngine()
        try output.bind(engine)
        try output.check(engine)
        var source = MIDIEndpointRef(), input = MIDIPortRef()
        try require(MIDISourceCreateWithProtocol(client, "NeiroKit private test" as CFString, s.proto, &source) == noErr,
                    "Cannot create the test source")
        defer { MIDIEndpointDispose(source) }
        try require(MIDIObjectSetIntegerProperty(source, kMIDIPropertyPrivate, 1) == noErr,
                    "Cannot keep the test source private")
        var privateFlag: Int32 = 0
        try require(MIDIObjectGetIntegerProperty(source, kMIDIPropertyPrivate, &privateFlag) == noErr && privateFlag == 1,
                    "Cannot confirm private MIDI source")
        let status = MIDIInputPortCreateWithProtocol(client, "NeiroKit test" as CFString, s.proto, &input) { data, _ in
            x.receive(data)
        }
        try require(status == noErr, "Cannot open the MIDI input")
        defer { MIDIPortDispose(input) }
        try require(MIDIPortConnectSource(input, source, nil) == noErr, "Cannot connect the test source")
        defer { MIDIPortDisconnectSource(input, source) }
        let format = x.live.audioFormat
        let node = AVAudioSourceNode(format: format, renderBlock: x.render)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        engine.prepare()
        var pass = Pass()
        pass.trials.reserveCapacity(count)
        // Only the private test sender waits. A coalesced wake-up can skip
        // hundreds of chosen phase slots. Use a dedicated one-shot timer.
        let signal = DispatchSemaphore(value: 0)
        let sender = DispatchQueue(label: "NeiroTiming.Sender", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: sender)
        timer.setEventHandler { signal.signal() }
        timer.activate()
        defer { timer.cancel() }
        try engine.start()
        do {
            defer { engine.stop() }
            try output.check(engine)
            for index in 1...count {
                try s.start(x.live)
                x.command.store(index, ordering: .releasing)
                try x.wait(for: index, engine: engine) { x.ready.load(ordering: .acquiring) == index }
                // Choose a phase relative to a hardware timestamp. A late
                // wake-up still counts. Measure from the actual send time.
                let anchor = x.warmStamp.load(ordering: .relaxed)
                try require(anchor > 0, "Warm callback supplied no host clock")
                let position = phase(index - 1, count, parity)
                let offset = (Double(position) + 0.5) * s.duration / Double(count * 2)
                let delay = (offset - min(1_000, s.duration * 0.2)) / s.micros
                let deadline = UInt64(Int64(anchor) + Int64(delay.rounded()))
                let wake = deadline - UInt64(220 / s.micros)
                let now = mach_absolute_time()
                if now < wake {
                    let nanos = Int(Double(wake - now) * s.micros * 1000)
                    timer.schedule(deadline: .now() + .nanoseconds(nanos), leeway: .nanoseconds(0))
                    let status = signal.wait(timeout: .now() + .seconds(1))
                    try require(status == .success, "Sender timer failed to fire")
                }
                var sent = mach_absolute_time()
                while sent < deadline { sent = mach_absolute_time() }
                let response = s.packet(sent, 0..<s.keys.count) { MIDIReceivedEventList(source, $0) }
                try require(response == noErr, "Core MIDI send failed")
                try x.wait(for: index, engine: engine) {
                    x.count.load(ordering: .acquiring) >= index && x.done.load(ordering: .acquiring) == index
                }
                let received = x.arrived.load(ordering: .acquiring)
                let submitted = x.submitted.load(ordering: .acquiring)
                let hit = x.hit
                if references[hit.block] == nil {
                    references[hit.block] = try s.reference(hit.block, backing: backing)
                }
                guard let ref = references[hit.block], let slotIndex = ref.bits[x.samples()], s.refresh || slotIndex == 0 else {
                    throw NeiroError.output("No exact whole-chord match at a legal boundary for trial \(index)")
                }
                try require(x.count.load(ordering: .acquiring) == index &&
                            x.packetStamp.load(ordering: .acquiring) == sent, "Packet stamp or count changed")
                try require(received >= sent && submitted >= received && hit.end >= received, "Inconsistent host clock")
                func elapsed(_ a: UInt64, _ b: UInt64) -> Double {
                    (Double(a) - Double(b)) * s.micros
                }
                let first = ref.offsets[slotIndex]
                let onset = elapsed(hit.stamp, sent) + Double(first) * s.ticks * s.micros
                pass.trials.append(Trial(
                    phase: position, slot: slotIndex, first: first, sendError: elapsed(sent, deadline),
                    midi: elapsed(received, sent), submit: elapsed(submitted, received),
                    render: elapsed(hit.end, hit.start), cpu: Double(hit.cpu) / 1000,
                    heldCPU: Double(x.heldCPU) / (1000 * Double(warm - 1)),
                    onset: onset, ready: elapsed(hit.end, sent)))
            }
            try output.check(engine)
        }
        try require(x.live.overruns == 0 && x.failure.load(ordering: .acquiring) == 0,
                    "MIDI overrun or audio error")
        pass.active = x.active
        pass.gaps = x.gaps
        pass.late = x.late
        pass.cpuLate = x.cpuLate
        return pass
    }
}
