// SPDX-License-Identifier: MIT
// Timestamped live input including MIDI dispatch. No device I/O.
import Darwin
import Foundation
import NeiroCore

private func check(_ ok: Bool, _ message: StaticString) {
    if !ok {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
}

private struct Event {
    let time: UInt64
    let status, a, b, port: UInt8
}

private enum Mixer: String, CaseIterable {
    case held, pan, sends, combined, spread
    var keys: Int { self == .combined ? 8 : 32 }
}

private enum Breath: String, CaseIterable {
    case held, ordinary, unassigned, pressure, texture
    var vl: Bool { self == .unassigned || self == .pressure || self == .texture }
}

private enum Gesture: String, CaseIterable {
    case held, single, pan, staggered, bend, pedals, gaps, repeatKey, keyboard
    case level, brightness, history, strength, sends, releaseOrder

    var denseOnly: Bool {
        switch self {
        case .level, .brightness, .history, .strength, .sends, .releaseOrder: true
        default: false
        }
    }
}

// One prepared piano across both ports. Generate the messages before
// timing. The timed block includes submission through the live queue.
private struct Ensemble {
    let parts, keys: Int
    let gesture: Gesture
    let layers: Bool

    var name: String { "\(layers ? "layers" : "parts")-\(gesture.rawValue)-\(parts)x\(keys)" }

    func play(rate: Int, frames: Int, add: (Int, UInt8, UInt8, UInt8, Int) -> Void) {
        for p in 0..<parts {
            add(0, 0xb0, 91, 0, p)
            add(0, 0xb0, 93, 0, p)
            for t in stride(from: 0, to: frames, by: rate) {
                for k in 0..<keys {
                    let note = UInt8(48 + (p + 3 * k) % 24)
                    let velocity = gesture == .strength ? UInt8(61 + 2 * p) : 104
                    let early = gesture == .releaseOrder ? p * (rate / 200) : 0
                    add(t, 0x90, note, velocity, p)
                    add(t + rate * 4 / 5 - early, 0x80, note, 0, p)
                }
                // Leave holes throughout the storage while the last
                // part still sounds. Controllers continue on every part.
                if gesture == .gaps && p % 4 != 3 { add(t + rate / 8, 0xb0, 120, 0, p) }
            }
        }
        let step = rate / 125
        for start in stride(from: 0, to: frames, by: step) {
            let i = start / step
            let change = UInt8((i * 13) & 63)
            switch gesture {
            case .held, .strength, .releaseOrder:
                return
            case .level, .brightness:
                let cc: UInt8 = gesture == .level ? 7 : 74
                for p in 0..<parts { add(start, 0xb0, cc, 16 + UInt8(p) + change, p) }
            case .history:
                // First diverge, then restore identical controller values.
                // Filter histories may continue to differ.
                if i % 16 < 2 {
                    for p in 0..<parts {
                        add(start, 0xb0, 74, i % 16 == 0 ? UInt8(32 + p) : 64, p)
                    }
                }
            case .sends:
                for p in 0..<parts {
                    let v = UInt8(p) + change
                    add(start, 0xb0, 91, p % 3 == 0 ? 0 : v, p)
                    add(start, 0xb0, 93, p % 3 == 2 ? v : 0, p)
                }
            case .single:
                add(start, 0xb0, 11, 64 + change, i % parts)
            case .repeatKey:
                let p = i % parts
                add(start, 0x90, 76, 80 + change / 2, p)
                add(start + step / 2, 0x80, 76, 0, p)
            case .pan, .staggered, .gaps, .keyboard:
                for p in 0..<parts {
                    let offset = gesture == .staggered ? step * p / parts : 0
                    add(start + offset, 0xb0, 10, UInt8(p) + change, p)
                }
                // Play a separate line in the same blocks as the pan
                // changes. Send all controllers before starting the note.
                if gesture == .keyboard && i % 8 == 1 && start + 3 * step < frames {
                    let p = (i / 8) % parts
                    let note = UInt8(76 + (i / 8) % 8)
                    add(start, 0x90, note, 80 + change / 2, p)
                    add(start + 3 * step, 0x80, note, 0, p)
                }
            case .bend:
                for p in 0..<parts { add(start, 0xe0, UInt8(p), 32 + change, p) }
            case .pedals:
                for p in 0..<parts { add(start, 0xb0, i & 1 == 0 ? 64 : 66, i & 2 == 0 ? 127 : 0, p) }
            }
        }
    }
}

// Gate Reverb parameters are the GS values for type, pre-delay and gate
// time. Keep a matching bypass and the default program from --gs.
private enum Gate: String, CaseIterable {
    case bypass, normal, reverse, sweep1, sweep2, long

    var settings: (shape: UInt8, delay: UInt8, width: UInt8)? {
        switch self {
        case .bypass: return nil
        case .normal: return (0, 5, 12)
        case .reverse: return (1, 29, 2)
        case .sweep1: return (2, 0, 0)
        case .sweep2: return (3, 25, 3)
        case .long: return (0, 127, 99)
        }
    }
}

// Keep the notes independent of the callback size. Use the same wheel
// position for both kinds of modulation and vary only the XG depth.
private enum Vibrato: String, CaseIterable {
    case plain, pitch, level, offset, sweep

    var depth: UInt8 {
        switch self {
        case .plain, .pitch: 0
        case .level, .offset, .sweep: 32
        }
    }

    func play(keys: Int, rate: Int, frames: Int, add: (Int, UInt8, UInt8, UInt8, Int) -> Void) {
        if self == .sweep {
            let step = rate / 200
            for t in stride(from: 0, to: frames, by: step) {
                add(t, 0xb0, 1, UInt8(32 + abs(64 - (t / step) % 128)), 0)
            }
        } else {
            add(0, 0xb0, 1, self == .plain ? 0 : 96, 0)
        }
        for start in stride(from: 0, to: frames, by: rate) {
            for i in 0..<keys {
                let key = UInt8(60 - keys / 2 + i)
                let t = start + (self == .offset ? 5 * i : 0)
                add(t, 0x90, key, 102, 0)
                add(t + rate * 9 / 10, 0x80, key, 0, 0)
            }
        }
    }
}

private enum Mode: String {
    case vibrato = "--vibrato"
    case gate = "--gate"
    case parts = "--parts", layers = "--layers"

    var ensemble: Bool { self == .parts || self == .layers }
    case breath = "--breath"
    case standard = "", xg = "--xg", motion = "--motion", gs = "--gs", mixer = "--mixer"

    var cases: [Performance] {
        switch self {
        case .layers:
            return Gesture.allCases.compactMap { gesture -> Performance? in
                guard gesture.denseOnly || gesture == .held || gesture == .pan else { return nil }
                let score = Ensemble(parts: 32, keys: 8, gesture: gesture, layers: true)
                return Performance(score.name, 8, ensemble: score)
            }
        case .parts:
            return [(1, 8), (8, 8), (32, 2), (32, 8)].flatMap { count, keys in
                Gesture.allCases.compactMap { gesture -> Performance? in
                    if gesture.denseOnly { return nil }
                    if count == 1 && (gesture == .staggered || gesture == .gaps) { return nil }
                    let score = Ensemble(parts: count, keys: keys, gesture: gesture, layers: false)
                    return Performance(score.name, keys, ensemble: score)
                }
            }
        case .vibrato:
            return Vibrato.allCases.flatMap { mode in
                [1, 8, 32].compactMap { n -> Performance? in
                    if n == 1 && mode == .offset { return nil }
                    return Performance("vibrato-\(mode.rawValue)-\(n)", n, room: 0, chorus: 0, vibrato: mode)
                }
            }
        case .standard:
            return [
                .init("idle", 0), .init("single", 1), .init("pedal", 8),
                .init("expression", 8, controls: .pressure),
                .init("effects", 8, controls: .pressure, room: 64, chorus: 40),
                .init("chord", 64)
            ]
        case .xg:
            return [
                .init("xg-idle", 0), .init("xg-dry", 1, room: 0, chorus: 0), .init("xg-single", 1),
                .init("xg-single-chorus", 1, room: 0, chorus: 40),
                .init("xg-single-both", 1, room: 64, chorus: 40),
                .init("xg-single-chain", 1, room: 64, chorus: 40, chain: true),
                // Keep wheel-only input separate from pressure.
                .init("xg-pedal", 8, controls: .wheel, room: 0, chorus: 0),
                .init("xg-pressure", 8, controls: .pressure, room: 0, chorus: 0),
                .init("xg-room", 8, controls: .pressure, room: 64, chorus: 0),
                .init("xg-chorus", 8, controls: .pressure, room: 0, chorus: 40),
                .init("xg-both", 8, controls: .pressure, room: 64, chorus: 40),
                .init("xg-chain", 8, controls: .pressure, room: 64, chorus: 40, chain: true),
                .init("xg-chord", 64, room: 64, chorus: 40)
            ]
        case .breath:
            return [1, 8, 32].flatMap { keys in
                Breath.allCases.map {
                    Performance("breath-" + $0.rawValue + "-\(keys)", keys, room: 0, chorus: 0, breath: $0)
                }
            }
        case .motion:
            // One program per family in the system chorus slot.
            let types: [(String, UInt8)] = [
                ("chorus", 0x41), ("celeste", 0x42), ("flanger", 0x43),
                ("symphonic", 0x44), ("phaser", 0x48), ("ensemble", 0x57)
            ]
            return [1, 8].flatMap { keys in
                types.map { name, type in
                    Performance("\(name)-\(keys)", keys, controls: keys == 1 ? .none : .pressure,
                                room: 0, chorus: 64, motion: type)
                }
            }
        case .gate:
            return [1, 8].flatMap { count in
                Gate.allCases.map { gate in
                    Performance("gate-\(gate.rawValue)-\(count)", count, controls: .breath,
                                insertion: gate == .bypass ? 0 : 0x0156, gate: gate)
                }
            }
        case .gs:
            let groups = [0...0, 0x100...0x103, 0x110...0x111, 0x120...0x126, 0x130...0x131,
                          0x140...0x144, 0x150...0x157, 0x160...0x161, 0x170...0x173,
                          0x200...0x20b, 0x300...0x300, 0x400...0x406, 0x500...0x500, 0x1100...0x1108]
            return groups.joined().map {
                Performance(String(format: "gs-%04x", $0), 8, controls: .breath, insertion: $0)
            }
        case .mixer:
            return Mixer.allCases.map {
                Performance("mix-" + $0.rawValue, $0.keys, mixer: $0, insertion: 0)
            }
        }
    }
}

private struct Performance {
    enum Controls { case none, wheel, pressure, breath }
    let name: String
    let keys: Int
    let controls: Controls
    let room, chorus: UInt8?
    let chain: Bool
    let motion: UInt8?
    let mixer: Mixer?
    let insertion: Int?
    let gate: Gate?
    let breath: Breath?
    let ensemble: Ensemble?
    let vibrato: Vibrato?

    init(_ name: String, _ keys: Int, controls: Controls = .none, room: UInt8? = nil,
         chorus: UInt8? = nil, chain: Bool = false, motion: UInt8? = nil,
         mixer: Mixer? = nil, insertion: Int? = nil, gate: Gate? = nil,
         breath: Breath? = nil, ensemble: Ensemble? = nil, vibrato: Vibrato? = nil) {
        self.name = name
        self.keys = keys
        self.controls = controls
        self.room = room
        self.chorus = chorus
        self.chain = chain
        self.motion = motion
        self.mixer = mixer
        self.insertion = insertion
        self.gate = gate
        self.breath = breath
        self.ensemble = ensemble
        self.vibrato = vibrato
    }

    func setup(_ live: OpaquePointer) {
        func send(_ message: [UInt8]) {
            #if NEIRO_NO_LIVE_SYSEX
            check(false, "This workload requires live SysEx support (0.9.0 or later)")
            #else
            check(neiro_live_send_sysex(live, 0, message, message.count, 0) != 0, "MIDI setup failed")
            #endif
        }
        func dt1(_ data: [UInt8]) {
            let checksum = (0 &- data.reduce(0, &+)) & 127
            send([0xf0, 0x41, 0x10, 0x42, 0x12] + data + [checksum, 0xf7])
        }
        func parameter(_ body: [UInt8]) { send([0xf0, 0x43, 0x10, 0x4c] + body + [0xf7]) }

        if ensemble?.layers == true {
            // Select melodic mode for channel 10 on both ports.
            parameter([8, 9, 7, 0])
            parameter([8, 25, 7, 0])
        }
        if let vibrato {
            // XG part 1, modulation wheel amplitude modulation depth.
            parameter([8, 0, 0x22, vibrato.depth])
        }
        if let breath, breath.vl {
            // Only 0:0 is prepared. Bank 97 falls back to that same
            // program. Send edits explicitly so older builds can run
            // the same assignment without a new configuration flag.
            check(neiro_live_send(live, 0, 0xb0, 0, 97, 0) != 0 &&
                  neiro_live_send(live, 0, 0xb0, 32, 112, 0) != 0 &&
                  neiro_live_send(live, 0, 0xc0, 0, 0, 0) != 0, "VL selection failed")
            if breath != .unassigned {
                parameter([9, 0, 3, 2])
                parameter([9, 0, 4, 127])
            }
            if breath == .texture {
                // Breath noise follows the same controller as pressure.
                parameter([9, 0, 11, 2])
                parameter([9, 0, 12, 96])
            }
        }
        if let program = insertion {
            // Repeat strikes on part 1 in Full Multi on both versions.
            // A long release may otherwise be cut by Limited Multi
            // before the mixer or effect performs the same work.
            dt1([0x40, 0x11, 0x14, 2])
            // Pin the system returns before comparing insertions.
            dt1([0x40, 1, 0x3b, 8])
            dt1([0x40, 1, 0x3c, 80])
            dt1([0x40, 1, 0x3d, 3])
            dt1([0x40, 1, 0x3e, 19])
            dt1([0x40, 1, 0x59, 80])
            dt1([0x40, 0x41, 0x22, 1])
            dt1([0x40, 3, 0, UInt8(program >> 8), UInt8(program & 127)])
            if let g = gate?.settings {
                dt1([0x40, 3, 3, g.shape])
                dt1([0x40, 3, 4, g.delay])
                dt1([0x40, 3, 5, g.width])
            }
            dt1([0x40, 3, 0x1b, 2])
            dt1([0x40, 3, 0x1c, 80])
        }
        // A zone may specify a send even when CC91 or CC93 is zero.
        if room == 0 { parameter([2, 1, 0, 0, 0]) }
        if chorus == 0 { parameter([2, 1, 0x20, 0, 0]) }
        if let motion { parameter([2, 1, 0x20, motion, 0]) }
        if chain {
            // Compressor, drive, auto-pan, chorus and reverb.
            parameter([3, 0, 0, 0x53, 0])
            parameter([3, 0, 12, 0])
            parameter([3, 1, 0, 0x4a, 0])
            parameter([3, 1, 12, 0])
            parameter([2, 1, 0x40, 0x47, 0])
            parameter([2, 1, 0x5b, 0])
            parameter([2, 1, 0x2e, 48])
        }
    }
}

private struct Timeline {
    let events: [Event]
    let blocks: [(time: UInt64, end: Int)]
    let microsecondsPerTick: Double

    init(_ part: Performance, rate: Int, frames: Int, seconds: Int) {
        var base = mach_timebase_info_data_t()
        check(mach_timebase_info(&base) == KERN_SUCCESS, "Clock conversion unavailable")
        let scale = Double(base.numer) / Double(base.denom)
        microsecondsPerTick = scale * 0.001
        func tick(_ frame: Int) -> UInt64 {
            1_000_000_000 + UInt64((Double(frame) * 1e9 / (Double(rate) * scale)).rounded())
        }
        var queue = [Event]()
        let total = rate * seconds
        func add(_ frame: Int, _ status: UInt8, _ a: UInt8, _ b: UInt8, _ route: Int = 0) {
            if frame < total {
                queue.append(Event(time: tick(frame), status: status | UInt8(route & 15),
                                   a: a, b: b, port: UInt8(route >> 4)))
            }
        }
        if let room = part.room { add(0, 0xb0, 91, room) }
        if let chorus = part.chorus { add(0, 0xb0, 93, chorus) }
        if let vibrato = part.vibrato {
            vibrato.play(keys: part.keys, rate: rate, frames: total, add: add)
        } else if let ensemble = part.ensemble {
            ensemble.play(rate: rate, frames: total, add: add)
        } else if let breath = part.breath {
            // A wind controller at 200 Hz, then denser automation on
            // chords. Keep all other channel controls stationary.
            for start in stride(from: 0, to: total, by: rate) {
                for i in 0..<part.keys {
                    let key = UInt8(part.keys == 1 ? 69 : 48 + i)
                    add(start, 0x90, key, 115)
                    add(start + 9 * rate / 10, 0x80, key, 0)
                }
            }
            let step = rate / (part.keys == 1 ? 200 : 1000)
            for t in stride(from: 0, to: total, by: step) where breath != .held {
                add(t, 0xb0, 2, UInt8(abs(127 - t / step % 254)))
            }
        } else if let mixer = part.mixer {
            // Repeat a playable chord. Compare simultaneous messages and
            // the same controls at different sample offsets. The small
            // chord at 200 Hz represents a lighter automation stream.
            for start in stride(from: 0, to: total, by: rate) {
                for i in 0..<mixer.keys {
                    let key = UInt8(42 + i)
                    add(start, 0x90, key, 115)
                    add(start + 9 * rate / 10, 0x80, key, 0)
                }
            }
            let step = rate / (mixer == .combined ? 200 : 1000)
            for t in stride(from: 0, to: total, by: step) where mixer != .held {
                let n = t / step
                let offset = mixer == .spread ? step / 4 : 0
                if mixer != .sends { add(t, 0xb0, 10, UInt8(n % 128)) }
                if mixer != .pan {
                    add(t + offset, 0xb0, 91, UInt8(127 - n % 128))
                    add(t + 2 * offset, 0xb0, 93, UInt8(n % 80))
                    add(t + 3 * offset, 0xb0, 94, UInt8(n % 64))
                }
            }
        } else {
            let beat = part.keys == 8 ? rate / 3 : rate
            for start in stride(from: 0, to: total, by: beat) {
                let n = start / beat
                if part.keys == 8 { add(start, 0xb0, 64, n % 3 == 2 ? 0 : 127) }
                for i in 0..<part.keys {
                    let note = part.keys == 1 ? 69 : (part.keys == 8 ? 43 + n % 8 + 4 * i : 32 + i)
                    add(start, 0x90, UInt8(note), 115)
                    add(start + beat * 4 / 5, 0x80, UInt8(note), 0)
                }
            }
            if part.controls != .none {
                for t in stride(from: 0, to: total, by: rate / 200) {
                    let i = t / (rate / 200)
                    add(t, 0xe0, UInt8(i % 128), UInt8(60 + i % 8))
                    // Avoid wheel depth changes in the GS insertion comparison.
                    add(t, 0xb0, part.controls == .breath ? 2 : 1, UInt8(i % 80))
                    if part.controls == .pressure { add(t, 0xd0, UInt8(i % 112), 0) }
                    add(t + 9, 0xb0, 11, UInt8(64 + i % 64))
                }
            }
        }
        // Stable ordering keeps controllers, note-ons and pedal changes
        // in the same order at coincident host ticks.
        queue.sort { $0.time < $1.time }
        events = queue
        var end = 0
        blocks = stride(from: 0, to: total, by: frames).map { start in
            let limit = tick(start + frames)
            while end < queue.count && queue[end].time < limit { end += 1 }
            return (tick(start), end)
        }
    }
}

// Measure the same performance and counters first. Classify each block
// afterwards using the event ranges submitted to it, without timing the
// analysis itself. Note attacks take precedence over the other gestures.
private enum Segment: String, CaseIterable {
    case initial, attack, release, control, plain

    static var header: String {
        allCases.map { t in
            ["blocks", "events", "p50_us", "p99_us", "max_us", "late"].map { ",\(t.rawValue)_\($0)" }.joined()
        }.joined()
    }

    static func classify(_ line: Timeline, _ values: [Double], _ budget: Double) -> String {
        precondition(values.count == line.blocks.count)
        var samples: [Segment: [Double]] = [:]
        var events: [Segment: Int] = [:]
        var start = 0
        for (i, block) in line.blocks.enumerated() {
            let incoming = line.events[start..<block.end]
            let seg: Segment
            if i == 0 { seg = .initial }
            else if incoming.isEmpty { seg = .plain }
            else if incoming.contains(where: { $0.status & 0xf0 == 0x90 && $0.b != 0 }) { seg = .attack }
            else if incoming.contains(where: {
                ($0.status & 0xf0 == 0x80 || $0.status & 0xf0 == 0x90) ||
                ($0.status & 0xf0 == 0xb0 && ($0.a == 120 || $0.a == 123))
            }) { seg = .release }
            else { seg = .control }
            samples[seg, default: []].append(values[i])
            events[seg, default: 0] += incoming.count
            start = block.end
        }
        precondition(start == line.events.count)
        return allCases.map { t in
            guard let x = samples[t]?.sorted() else { return ",0,0,,,,0" }
            func p(_ q: Double) -> Double { x[Int(ceil(q * Double(x.count))) - 1] }
            return String(format: ",%d,%d,%.4f,%.4f,%.4f,%d",
                          x.count, events[t, default: 0], p(0.5), p(0.99), p(1.0), x.count { $0 > budget })
        }.joined()
    }
}


private func measure(_ live: OpaquePointer, _ part: Performance, _ line: Timeline,
                     rate: Int, frames: Int, traceCPU: Bool) {
    let count = line.blocks.count
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    defer { left.deallocate(); right.deallocate() }
    func reset() {
        neiro_live_panic(live)
        part.setup(live)
        neiro_live_render_planar(live, left, right, frames, 0)
    }
    var index = 0
    @inline(__always)
    func render(_ i: Int) {
        let block = line.blocks[i]
        while index < block.end {
            let m = line.events[index]
            check(neiro_live_send(live, UInt32(m.port), m.status, m.a, m.b, m.time) != 0, "MIDI queue overflow")
            index += 1
        }
        neiro_live_render_planar(live, left, right, frames, block.time)
    }
    let budget = Double(frames) * 1e6 / Double(rate)
    var trace = CPUTrace()
    var times = [Double](repeating: 0, count: count)
    var hash: UInt64 = 14695981039346656037
    var onset = -1
    reset()
    for i in 0..<count {
        let before = traceCPU ? threadNS() : 0
        let t = mach_absolute_time()
        render(i)
        times[i] = Double(mach_absolute_time() - t) * line.microsecondsPerTick
        if traceCPU {
            let after = threadNS()
            check(after >= before && after != 0, "Invalid thread clock")
            trace.record(frame: i * frames, elapsed: times[i],
                         cpu: Double(after - before) * 0.001, budget: budget)
        }
        for j in 0..<frames {
            let x = left[j], y = right[j]
            check(x.isFinite && y.isFinite, "Non-finite output")
            if onset < 0 && max(abs(x), abs(y)) >= 1e-6 { onset = i * frames + j }
            hash = (hash ^ UInt64(x.bitPattern)) &* 1099511628211
            hash = (hash ^ UInt64(y.bitPattern)) &* 1099511628211
        }
    }
    check((onset >= 0) == (part.keys != 0), "Unexpected onset. Use a melodic bank 0, program 0.")
    check(index == line.events.count && neiro_live_overruns(live) == 0, "Incomplete first pass")
    // Measure a second, identical performance without the cost of hashing
    // samples or taking timestamps between individual buffers.
    reset()
    index = 0
    let start = threadNS()
    for i in 0..<count { render(i) }
    let stop = threadNS()
    check(stop >= start && stop != 0, "Invalid thread clock")
    check(index == line.events.count && neiro_live_overruns(live) == 0, "Incomplete second pass")
    let cpu = Double(stop - start) * 0.001 / Double(count)
    let detail = part.ensemble == nil ? "" : Segment.classify(line, times, budget)
    times.sort()
    let late = times.count { $0 > budget }
    func cost(_ p: Double) -> Double { times[Int(ceil(p * Double(count))) - 1] }
    print(String(format: "%d,%d,%@,%d,%d,%d,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%016llx",
                 rate, frames, part.name, count, index, onset, cpu, 100 * cpu / budget,
                 cost(0.5), cost(0.99), cost(1), late, hash) + (traceCPU ? trace.columns : "") + detail)
}

@main private struct Instrument {
    static func main() {
        var args = CommandLine.arguments
        let traceCPU = args.last == "--trace-cpu"
        if traceCPU { args.removeLast() }
        guard (4...5).contains(args.count), let mode = Mode(rawValue: args.count == 5 ? args[4] : ""),
              let frames = Int(args[2]), (1...4096).contains(frames),
              let seconds = Int(args[3]), (1...60).contains(seconds) else { exit(2) }
        let source = neiro_bank_open_ex(args[1], NEIRO_BANK_MAPPED.rawValue, nil)
        check(source != nil, "Cannot open SF2")
        var piano = NeiroPresetAddress()
        let bank = neiro_bank_prepare(source, &piano, 1, 256 << 20, nil)
        neiro_bank_free(source)
        check(bank != nil, "Cannot prepare piano at 0:0 within 256 MiB")
        defer { neiro_bank_free(bank) }
        print("rate,frames,case,blocks,events,onset_frame,cpu_us,core_pct,p50_us,p99_us,max_us,late,pcm_hash" +
              (traceCPU ? CPUTrace.header : "") + (mode.ensemble ? Segment.header : ""))
        for rate in [48000, 96000] {
            let synth = neiro_synth_create(bank, Double(rate), mode.ensemble ? 1024 : 64)
            check(synth != nil, "Cannot initialize synthesizer")
            let flags = NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue
            let result: OpaquePointer?
            if mode == .standard || mode == .parts {
                result = neiro_live_create_ex(synth, &piano, flags, nil)
            } else {
                let profile = mode == .gs || mode == .gate || mode == .mixer ? NEIRO_SC88_PRO : NEIRO_XG
                check(neiro_synth_configure(synth, profile.rawValue, 0, nil, 0) != 0, "Profile unavailable")
                result = neiro_live_create_ex(synth, nil, flags, nil)
            }
            guard let live = result else {
                neiro_synth_free(synth)
                check(false, "Cannot create live instrument")
                return
            }
            defer { neiro_live_free(live) }
            for part in mode.cases {
                let line = Timeline(part, rate: rate, frames: frames, seconds: seconds)
                measure(live, part, line, rate: rate, frames: frames, traceCPU: traceCPU)
            }
        }
    }
}
