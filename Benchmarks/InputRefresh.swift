// SPDX-License-Identifier: MIT
// Submit an entire chord while another chord is still sounding. Match every
// sample against independently scheduled scalar events at known offsets.
import Darwin
import Foundation
import NeiroKit
import Synchronization

private let rate = 96_000
private let frames = 512
private let width = frames * 2
private let windows = 3
private let horizon = frames * windows
private let firstStamp: UInt64 = 100_000_000

private func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw NeiroError.output(message) }
}

private struct Pattern: Sendable {
    let bank: SoundFont
    let held, voices, keys: Int
    let setup: [UInt8] = [0xb0,91,0,0xb0,93,0,0xb1,91,0,0xb1,93,0]
    let previous, addition: [UInt8]
    let micros, ticks: Double

    init(_ sf: SoundFont, _ held: Int, _ keys: Int) {
        self.bank = sf
        self.held = held
        self.voices = max(held, 64)
        self.keys = keys
        previous = (0..<held).flatMap { i -> [UInt8] in [0x90, UInt8(36 + i % 64), 94] }
        addition = (0..<keys).flatMap { i -> [UInt8] in [0x91, UInt8(69 - keys/2 + i), 115] }
        var tb = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom > 0)
        let us = Double(tb.numer) * 0.001 / Double(tb.denom)
        micros = us
        ticks = 1_000_000 / Double(rate) / us
    }

    func make(_ enabled: Bool) throws -> LiveInstrument {
        let live = try LiveInstrument(prepared: bank, sampleRate: Double(rate),
                                      polyphony: voices, trimDefaultDelay: true)
        try require(!live.refreshesInputDuringRender, "Unexpected default")
        live.refreshesInputDuringRender = enabled
        try require(live.refreshesInputDuringRender == enabled, "Refresh configuration failed")
        return live
    }

    func checkHeld() throws -> Int {
        let direct = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: voices,
                                     configuration: .init())
        for b in [setup, previous] {
            for i in stride(from: 0, to: b.count, by: 3) {
                try require(direct.sendChannelMessage(b[i], b[i+1], b[i+2]), "Direct send failed")
            }
            _ = direct.render(frames: frames)
        }
        let actual = Int(direct.activeVoices)
        try require(held < voices ? (1..<voices).contains(actual) : actual == voices,
                    "Unexpected number of sounding voices")
        return actual
    }

    func time(_ frame: Int) -> UInt64 {
        firstStamp + UInt64((Double(frame) * ticks).rounded())
    }

    @inline(__always)
    func send(_ bytes: [UInt8], _ live: LiveInstrument, _ stamp: UInt64 = 0) -> Bool {
        bytes.withUnsafeBufferPointer { live.sendChannelMessages($0, at: stamp) }
    }

    @inline(__always)
    func render(_ live: LiveInstrument, _ pcm: UnsafeMutablePointer<Float>, _ time: UInt64) {
        live.render(left: .init(start: pcm, count: frames),
                    right: .init(start: pcm + frames, count: frames), at: time)
    }

    // Independent reference. The normal consumer receives the scalar notes
    // at entry, explicitly scheduled at the known sample. Also verify the
    // grouped API and requested policy against that exact reference.
    func reference(_ live: LiveInstrument, _ offset: Int, grouped: Bool) throws -> [UInt32] {
        let pcm = UnsafeMutablePointer<Float>.allocate(capacity: 2 * horizon)
        defer { pcm.deallocate() }
        live.panic()
        for bytes in [setup, previous] {
            try require(send(bytes, live), "Cannot prepare held chord")
            render(live, pcm, 0)
        }
        try require(UnsafeBufferPointer(start: pcm,count: width).contains { $0 != 0 }, "Silent chord")
        if offset < horizon {
            if grouped {
                try require(send(addition, live, time(offset)), "Grouped reference refused")
            } else {
                for i in stride(from: 0, to: addition.count, by: 3) {
                    try require(live.send(addition[i], addition[i+1], addition[i+2], at: time(offset)),
                                "Scalar reference refused")
                }
            }
        }
        for b in 0..<windows { render(live, pcm + b * width, time(b * frames)) }
        let out = UnsafeBufferPointer(start: pcm, count: 2 * horizon)
        try require(live.overruns == 0 && out.allSatisfy(\.isFinite), "Reference render failed")
        return out.map(\.bitPattern)
    }
}

private struct Match {
    let frame, change: Int
}

private struct References {
    let cases: [[UInt32]:Match]
    let held: Int
    let checksum: UInt64

    init(_ p: Pattern, _ refresh: Bool) throws {
        held = try p.checkHeld()
        let plain = try p.make(false)
        let alternate = try p.make(refresh)
        let sustained = try p.reference(plain,horizon,grouped:false)
        var signals = [[UInt32]:Match]()
        var hash: UInt64 = 14695981039346656037
        // The last control represents the entire observation without a
        // new note. No measured submission may match that control.
        for at in stride(from: 0, through: horizon, by: 64) {
            let bits = try p.reference(plain,at,grouped:false)
            let batch = try p.reference(alternate,at,grouped:true)
            try require(bits == batch && signals[bits] == nil, "Ambiguous or different control at \(at)")
            var first = horizon
            for i in bits.indices {
                hash = (hash ^ UInt64(bits[i])) &* 1099511628211
                if bits[i] != sustained[i] { first = min(first, i / width * frames + i % frames) }
            }
            try require(at == horizon || (at..<horizon).contains(first), "Control did not play on time")
            signals[bits] = Match(frame: at, change: first)
        }
        var corrupted = sustained
        corrupted[130] ^= 1
        try require(signals[corrupted] == nil, "Missed a one-bit change")
        cases = signals
        checksum = hash
    }
}

// Only the test driver and the simulated producer synchronize. There is no
// hook, signal, artificial delay or wait in the actual framework.
private struct Counts {
    var first = 0, middle = 0, next = 0
}

private final class Race: @unchecked Sendable {
    let armed = DispatchSemaphore(value: 0)
    let answered = DispatchSemaphore(value: 0)
    let begin = Atomic<UInt64>(0)
    let p: Pattern
    let live: LiveInstrument
    var sent: UInt64 = 0, submitted: UInt64 = 0
    var accepted = false
    let queue = DispatchQueue(label: "Input sender", qos: .userInitiated)

    init(_ pattern: Pattern, _ refresh: Bool) throws {
        p = pattern
        live = try pattern.make(refresh)
    }

    private func submit(_ delay: UInt64, _ time: UInt64, _ mode: Int) {
        defer { answered.signal() }
        armed.signal()
        var entry = begin.load(ordering: .acquiring)
        while entry == 0 { entry = begin.load(ordering: .acquiring) }
        while mach_absolute_time() < entry &+ delay {}
        sent = mach_absolute_time()
        let stamp = mode == 0 ? 0 : mode == 1 ? sent : time
        accepted = p.send(p.addition,live,stamp)
        submitted = mach_absolute_time()
    }

    func run(_ n: Int, _ refs: References, _ refresh: Bool) throws -> [Counts] {
        let pcm = UnsafeMutablePointer<Float>.allocate(capacity: horizon * 2)
        defer { pcm.deallocate() }
        var counts = Array(repeating: Counts(), count: 3)
        for q in 0..<n {
            live.panic()
            for bytes in [p.setup, p.previous] {
                try require(p.send(bytes,live), "Setup failed")
                p.render(live,pcm,0)
            }
            // Immediate and late timestamps request the earliest unwritten
            // frame. The third mode targets a specific frame in the block.
            let mode = q % 3
            let delay = q % 4 == 0 ? 0 : Double((q * 103) % 256) * Double(max(p.held*2, 40)) / 255
            let ticks = UInt64((delay / p.micros).rounded())
            let base = mach_absolute_time() + UInt64(500_000 / p.micros)
            let future = base + UInt64((192 * p.ticks).rounded())
            begin.store(0, ordering: .relaxed)
            queue.async { self.submit(ticks, future, mode) }
            try require(armed.wait(timeout: .now() + .seconds(3)) == .success, "No producer")
            let start = mach_absolute_time()
            begin.store(start, ordering: .releasing)
            p.render(live, pcm, base)
            let finish = mach_absolute_time()
            try require(answered.wait(timeout: .now() + .seconds(3)) == .success && accepted,
                        "No complete submission")
            try require(submitted >= sent && sent >= start && submitted < base, "Invalid timing")
            for b in 1..<windows {
                let t = base + UInt64((Double(b * frames) * p.ticks).rounded())
                p.render(live, pcm + b * width, t)
            }
            let bits = UnsafeBufferPointer(start: pcm, count: horizon * 2).map(\.bitPattern)
            guard let m = refs.cases[bits] else {
                throw NeiroError.output("No exact reference for trial \(q)")
            }
            let earliest = mode == 2 ? 192 : 0
            try require((earliest...frames).contains(m.frame), "Out-of-window event")
            try require(refresh || m.frame == earliest || m.frame == frames, "Unexpected partial render")
            try require(sent < finish || m.frame == frames, "Event changed completed frames")
            if m.frame == earliest { counts[mode].first += 1 }
            else if m.frame == frames { counts[mode].next += 1 }
            else { counts[mode].middle += 1 }
        }
        try require(live.overruns == 0 && live.lastRenderFrameCount == frames, "Live overrun")
        return counts
    }
}

@main enum InputCheck {
    static let usage = "Usage: benchmark-refresh.sh [--trials 12..100000] [--bank file.sf2]"

    static func run() throws {
        var args = CommandLine.arguments.dropFirst().makeIterator()
        var requested: Int?, url: URL?
        while let flag = args.next() {
            switch flag {
            case "--bank":
                guard url == nil, let path = args.next() else { throw NeiroError.output(usage) }
                url = URL(fileURLWithPath: path)
            case "--trials":
                guard requested == nil, let s = args.next(), let n = Int(s),
                      (12...100_000).contains(n) else { throw NeiroError.output(usage) }
                requested = n
            default:
                throw NeiroError.output(usage)
            }
        }
        let n = requested ?? 300
        let source = url ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        if url == nil { try TestSoundFont.data().write(to: source, options: .withoutOverwriting) }
        defer { if url == nil { try? FileManager.default.removeItem(at: source) } }
        let prepared = try SoundFont(url: source)
            .preparing([.init(bank: 0, program: 0)], maximumSampleBytes: 256 << 20)
        print("held,voices,keys,refresh,mode,trials,first,middle,next,controls,hash")
        for (held, keys) in [(12, 1), (64, 8), (256, 8), (1024, 8)] {
            let p = Pattern(prepared, held, keys)
            var expected: UInt64?
            for enabled in [false, true] {
                let refs = try References(p, enabled)
                try require(expected == nil || expected == refs.checksum, "Control waveform changed")
                expected = refs.checksum
                let race = try Race(p, enabled)
                let counts = try race.run(n, refs, enabled)
                for (i, mode) in ["immediate", "late", "scheduled"].enumerated() {
                    let c = counts[i]
                    let head = "\(held),\(refs.held),\(keys),\(enabled ? 1 : 0),\(mode)"
                    print("\(head),\(c.first+c.middle+c.next),\(c.first),\(c.middle),\(c.next)," +
                          "\(refs.cases.count),\(String(refs.checksum, radix: 16))")
                }
            }
        }
    }

    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data(("Input check failed: \(error)\n").utf8))
            exit(1)
        }
    }
}
