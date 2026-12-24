// SPDX-License-Identifier: MIT
import CoreMIDI
import Darwin
import Foundation
import NeiroKit

// Each trial starts with the same held chord. Compare the attack with a
// control run that sends the same edits but omits only the final key.
struct HeldChord {
    let rate: Double
    let frames: Int
    var report = true
    private static let group: UInt8 = 6

    enum Suite: String, CaseIterable {
        case tuning = "--held-tuning"
        case controls = "--held-controls"
        case wind = "--held-wind"
    }

    private enum Wind: String, CaseIterable {
        case breath, expression, brightness, expressionBreath, wheel, volume, mix, touch, ordinary
    }

    private enum Action {
        case wind(Wind)
        case tuning(Int), hold, lift, capture, release, soft, brightness, resonance, sweep, expression

        static let controls: [Self] = [.hold, .lift, .capture, .release, .soft,
                                       .brightness, .resonance, .sweep, .expression]

        var label: String {
            if case .tuning(let count) = self { return String(count) }
            if case .wind(let gesture) = self { return gesture.rawValue }
            return String(describing: self)
        }

        // Press the pedal while the keys are still down. Release the
        // keys before starting the clock for a pedal-up measurement.
        var heldBy: UInt8? {
            switch self {
            case .lift: 64
            case .release: 66
            default: nil
            }
        }
    }

    private struct Packet {
        var words: [UInt32] = []
        var count = 0

        init(midi2: Bool, action: Action, hit: Bool) {
            func append(_ bytes: [UInt32], _ pair: MIDIMessage_64) {
                if midi2 {
                    words.append(pair.word0)
                    words.append(pair.word1)
                    count += 1
                } else {
                    for b in bytes { words.append(0x2600_0000 | b) }
                    count += bytes.count
                }
            }
            func control(_ number: UInt8, _ value: UInt8) {
                let message = 0xb00000 | UInt32(number) << 8 | UInt32(value)
                append([message], MIDI2ControlChange(HeldChord.group, 0, number, UInt32(value) << 25))
            }
            switch action {
            case .hold: control(64, 127)
            case .lift: control(64, 0)
            case .capture: control(66, 127)
            case .release: control(66, 0)
            case .soft: control(67, 127)
            case .brightness: control(74, 40)
            case .resonance: control(71, 89)
            case .sweep:
                control(71, 89)
                control(74, 40)
                control(11, 106)
            case .expression: control(11, 106)
            case .wind(let gesture):
                switch gesture {
                case .breath: control(2, 66)
                case .expression, .expressionBreath, .ordinary: control(11, 106)
                case .brightness: control(74, 40)
                case .wheel: control(1, 103)
                case .volume:
                    control(7, 118)
                    control(11, 98)
                case .mix:
                    control(74, 42)
                    control(71, 95)
                    control(2, 94)
                    control(11, 90)
                case .touch:
                    append([0xd06200], MIDI2ChannelPressure(HeldChord.group, 0, 98 << 25))
                }
            case .tuning(let edits):
                for i in 0..<edits {
                    let index = UInt32(i % 3)
                    let high = UInt32([2, 65, 62][i % 3] + (i / 3) % 7)
                    let low = UInt32((i * 17 + 31) % 96)
                    let value = high << 25 | low << 18
                    append([0xb06500, 0xb06400 | index, 0xb00600 | high, 0xb02600 | low],
                           MIDI2RegisteredControl(HeldChord.group, 0, 0, UInt8(index), value))
                }
            }
            // Use a separate channel so a repeated key on the first
            // channel cannot terminate a held note.
            if hit {
                append([0x91456f], MIDI2NoteOn(HeldChord.group, 1, 69, 0, 0, 0xdfff))
            }
        }

        func withList<T>(midi2: Bool, _ body: (UnsafeMutablePointer<MIDIEventList>) throws -> T) rethrows -> T {
            let stride = MemoryLayout<MIDIEventList>.stride
            let size = 20 + MemoryLayout<UInt32>.size * words.count
            let n = (size + stride - 1) / stride
            let list = UnsafeMutablePointer<MIDIEventList>.allocate(capacity: n)
            defer { list.deallocate() }
            let initial = MIDIEventListInit(list, midi2 ? ._2_0 : ._1_0)
            let added = MIDIEventListAdd(list, n * stride, initial, 0, words.count, words)
            precondition(list.pointee.numPackets == 1 && added.pointee.wordCount == words.count)
            return try body(list)
        }
    }

    private func prepare(_ live: LiveInstrument, _ keys: Int, _ action: Action,
                         _ pcm: UnsafeMutableBufferPointer<Float>) {
        live.panic()
        for channel: UInt8 in 0...1 {
            precondition(live.send(0xb0 | channel, 91, 0) && live.send(0xb0 | channel, 93, 0))
        }
        if case .wind(let gesture) = action, gesture != .ordinary {
            // XG 97/112 permits the basic GM program when a VL bank is absent.
            precondition(live.send(0xb0, 0, 97) && live.send(0xb0, 32, 112) && live.send(0xc0, 0))
            switch gesture {
            case .expressionBreath:
                precondition(live.sendSystemExclusive([0xf0, 0x43, 0x10, 0x57, 0, 0, 0x0b, 1, 0xf7]))
            case .touch:
                precondition(live.sendSystemExclusive([0xf0, 0x43, 0x10, 0x57, 0, 0, 0x10, 2, 0xf7]))
            default: break
            }
        }
        // A bend away from center makes the sensitivity changes audible.
        precondition(live.send(0xe0, 0, 96))
        for i in 0..<keys {
            precondition(live.send(0x90, UInt8(60 + i - keys / 2), 96))
        }
        // Preserve the same sample age in every trial. Allow one frame
        // for the pedal and key releases if we are timing a pedal lift.
        var left = Int(rate) / 375 - (action.heldBy == nil ? 0 : 1)
        while left > 0 {
            let n = min(frames, left)
            live.render(into: .init(start: pcm.baseAddress, count: 2 * n))
            left -= n
        }
        if let pedal = action.heldBy {
            precondition(live.send(0xb0, pedal, 127))
            for i in 0..<keys {
                precondition(live.send(0x80, UInt8(60 + i - keys / 2), 0))
            }
            live.render(into: .init(start: pcm.baseAddress, count: 2))
        }
    }

    private func measure(_ bank: SoundFont, _ keys: Int, _ action: Action, _ midi2: Bool,
                         _ trials: Int, _ iteration: Int, _ us: Double) throws -> (UInt64, Int) {
        let profile: MIDIProfile
        if case .tuning = action { profile = .automatic } else { profile = .xg }
        var configuration = MIDIConfiguration(profile: profile)
        if case .wind = action { configuration.useBreathForVLPressure = true }
        let live = try LiveInstrument(prepared: bank, sampleRate: rate, polyphony: 256,
                                      trimDefaultDelay: true, configuration: configuration)
        let backing = Packet(midi2: midi2, action: action, hit: false)
        let attack = Packet(midi2: midi2, action: action, hit: true)
        var reference = [Float](repeating: .nan, count: 2 * frames)
        backing.withList(midi2: midi2) { events in
            reference.withUnsafeMutableBufferPointer { pcm in
                prepare(live, keys, action, pcm)
                precondition(live.receiveTranslatingMIDI2(events, group: Self.group) == backing.count)
                live.render(into: pcm)
            }
        }
        guard reference.allSatisfy(\.isFinite), keys == 0 || reference.contains(where: { $0 != 0 }) else {
            throw Failure("Silent or invalid backing. Try the generated bank.")
        }
        var output = [Float](repeating: .nan, count: reference.count)
        var times = [UInt64](repeating: 0, count: trials)
        var cpu = times
        var late = 0, lateCPU = 0, both = 0
        let budget = Double(frames) * 1_000_000 / rate
        var hash: UInt64 = 14695981039346656037
        var onset: Int?
        try attack.withList(midi2: midi2) { events in
            try output.withUnsafeMutableBufferPointer { pcm in
                for trial in -8..<trials {
                    prepare(live, keys, action, pcm)
                    let charged = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    let start = mach_absolute_time()
                    let accepted = live.receiveTranslatingMIDI2(events, group: Self.group)
                    live.render(into: pcm)
                    let wall = mach_absolute_time() - start
                    let thread = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - charged
                    precondition(accepted == attack.count && live.overruns == 0)
                    if trial < 0 { continue }
                    times[trial] = wall
                    cpu[trial] = thread
                    if Double(wall) * us > budget {
                        late += 1
                        if Double(thread) / 1_000 > budget { both += 1 }
                    }
                    if Double(thread) / 1_000 > budget { lateCPU += 1 }
                    var first: Int?
                    for j in pcm.indices {
                        let sample = pcm[j]
                        precondition(sample.isFinite)
                        if first == nil && sample != reference[j] { first = j / 2 }
                        hash = (hash ^ UInt64(sample.bitPattern)) &* 1099511628211
                    }
                    guard let first, onset == nil || onset == first else {
                        throw Failure("Missing or variable attack at \(keys) keys, \(action.label). Try the generated bank.")
                    }
                    onset = first
                }
            }
        }
        func describe(_ values: [UInt64], _ unit: Double) -> String {
            let sorted = values.sorted()
            let mean = values.reduce(0.0) { $0 + Double($1) } / Double(trials)
            let p99 = Int(ceil(0.99 * Double(trials))) - 1
            return [mean, Double(sorted[p99]), Double(sorted[trials - 1])].map {
                String(format: "%.5f", $0 * unit)
            }.joined(separator: ",")
        }
        if report {
            let time = describe(times, us), charge = describe(cpu, 0.001)
            print("\(iteration),\(Int(rate)),\(frames),\(keys),\(action.label),\(midi2 ? 2 : 1),\(attack.count),\(trials),\(time),\(charge),\(late),\(lateCPU),\(both),\(onset!),\(String(hash, radix: 16))")
        }
        return (hash, onset!)
    }

    func run(_ bank: SoundFont, _ trials: Int, _ rounds: Int, _ us: Double, suite: Suite) throws {
        let actions: [Action] = switch suite {
        case .tuning: [1, 3, 48].map(Action.tuning)
        case .controls: Action.controls
        case .wind: Wind.allCases.map(Action.wind)
        }
        if report {
            let field = suite == .tuning ? "edits" : "control"
            print("round,rate,frames,keys,\(field),midi,messages,trials,mean,p99,max,cpu,cpu99,cpuMax,late,lateCPU,both,onset,hash")
        }
        for iteration in 0..<rounds {
            for keys in [0, 1, 8, 32, 96] {
                for (index, action) in actions.enumerated() {
                    let order: Int
                    if case .tuning(let edits) = action { order = edits } else { order = index }
                    let reverse = (iteration + keys + order) % 2 == 1
                    let a = try measure(bank, keys, action, reverse, trials, iteration, us)
                    let b = try measure(bank, keys, action, !reverse, trials, iteration, us)
                    if a != b { throw Failure("PCM or onset mismatch at \(keys) keys, \(action.label)") }
                }
            }
        }
    }
}
