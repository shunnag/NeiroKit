// SPDX-License-Identifier: MIT
import AVFAudio
import CoreMIDI
import Darwin
import Foundation
import NeiroKit
import Synchronization

struct Hit {
    var block = -1
    var start: UInt64 = 0, end: UInt64 = 0, stamp: UInt64 = 0, cpu: UInt64 = 0
}

// The driver gives the render callback exclusive ownership of live's
// render state, hit and pcm with command. It waits for done before
// reading those fields, and for count before reading MIDI timestamps.
// The input port is private. One packet is in flight at a time.
final class Probe: @unchecked Sendable {
    private var width: Int { score.width }
    let score: Score
    let live: LiveInstrument
    private let pcm, dry: UnsafeMutablePointer<Float>
    private(set) var heldCPU = UInt64(0)
    let warmStamp = Atomic<UInt64>(0)
    let command = Atomic<Int>(0), ready = Atomic<Int>(0), done = Atomic<Int>(0)
    let failure = Atomic<Int>(0), count = Atomic<Int>(0)
    let arrived = Atomic<UInt64>(0), submitted = Atomic<UInt64>(0), packetStamp = Atomic<UInt64>(0)
    private var current = 0, cursor = 0, previous: Double?
    private(set) var hit = Hit()
    private(set) var active = 0, gaps = 0, late = 0, cpuLate = 0

    init(_ score: Score, backing: [Float]) throws {
        let width = score.width
        self.score = score
        live = try score.make()
        dry = .allocate(capacity: backing.count)
        dry.initialize(from: backing, count: backing.count)
        pcm = .allocate(capacity: width * 2)
        pcm.initialize(repeating: 0, count: width * 2)
    }
    deinit {
        dry.deallocate()
        pcm.deallocate()
    }

    func receive(_ events: UnsafePointer<MIDIEventList>) {
        let enter = mach_absolute_time()
        guard events.pointee.protocol == score.proto, events.pointee.numPackets == 1,
              events.pointee.packet.wordCount == score.words.count else {
            failure.store(1, ordering: .releasing)
            return
        }
        let accepted = live.receiveTranslatingMIDI2(events, group: 0)
        let end = mach_absolute_time()
        if accepted != score.keys.count {
            failure.store(2, ordering: .releasing)
            return
        }
        arrived.store(enter, ordering: .relaxed)
        submitted.store(end, ordering: .relaxed)
        packetStamp.store(events.pointee.packet.timeStamp, ordering: .relaxed)
        count.wrappingAdd(1, ordering: .releasing)
    }

    func samples() -> [UInt32] {
        UnsafeBufferPointer(start: pcm, count: width * 2).map(\.bitPattern)
    }

    func pull(_ begin: UInt64, _ stamp: UInt64) {
        let target = command.load(ordering: .acquiring)
        if target == done.load(ordering: .relaxed) { return }
        if target != current {
            current = target
            cursor = 0
            hit = Hit()
            heldCPU = 0
        }
        if cursor >= timeoutBlocks {
            failure.store(3, ordering: .releasing)
            return
        }
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let second = hit.block >= 0
        let start = mach_absolute_time()
        score.play(live, pcm + (second ? width : 0), stamp)
        let end = mach_absolute_time()
        let cost = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
        if !second {
            let any = memcmp(dry + cursor * width, pcm, width * MemoryLayout<Float>.stride) != 0
            if cursor > 0 && cursor < warm {
                heldCPU += cost
            }
            if any {
                if cursor < warm || cursor == timeoutBlocks - 1 {
                    failure.store(4, ordering: .releasing)
                    return
                }
                hit = Hit(block: cursor, start: start, end: end, stamp: stamp, cpu: cost)
            }
        }
        let elapsed = Double(mach_absolute_time() - begin) * score.micros
        let budget = score.duration
        if elapsed > budget { late += 1 }
        if Double(cost) * 0.001 > budget { cpuLate += 1 }
        active += 1
        cursor += 1
        if cursor == warm {
            warmStamp.store(stamp, ordering: .relaxed)
            ready.store(target, ordering: .releasing)
        }
        // The driver reads both captured blocks only after this signal.
        if second { done.store(target, ordering: .releasing) }
    }

    // The device never receives the synthesized PCM, even on an error.
    func render(_ silent: UnsafeMutablePointer<ObjCBool>, _ stamp: UnsafePointer<AudioTimeStamp>,
                _ frames: UInt32, _ out: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let begin = mach_absolute_time()
        let buffers = UnsafeMutableAudioBufferListPointer(out)
        for i in buffers.indices {
            let b = buffers[i]
            if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) }
        }
        silent.pointee = true
        if frames == 0 || failure.load(ordering: .relaxed) != 0 { return noErr }
        let s = stamp.pointee
        guard s.mFlags.contains(.sampleTimeValid), s.mFlags.contains(.hostTimeValid), s.mHostTime > 0,
              Int(frames) == width / 2 else {
            failure.store(5, ordering: .releasing)
            return noErr
        }
        if let previous, previous + Double(frames) != s.mSampleTime { gaps += 1 }
        previous = s.mSampleTime
        pull(begin, s.mHostTime)
        return noErr
    }

    // An output change can stop the engine without another render callback.
    // Check its state on the waiting thread, only after a timeout.
    enum Stall: String {
        case engine = "Audio engine stopped. Check the output route and restart the measurement"
        case warmup = "No audio warmup"
        case input = "No MIDI input callback completed"
        case render = "No completed chord after MIDI input"

        static func reason(running: Bool, trial: Int, ready: Int, received: Int) -> Self {
            if !running { return .engine }
            if ready < trial { return .warmup }
            return received < trial ? .input : .render
        }
    }

    func wait(for trial: Int, engine: AVAudioEngine, until condition: () -> Bool) throws {
        let deadline = mach_absolute_time() + UInt64(2e6 / score.micros)
        while !condition() {
            let code = failure.load(ordering: .acquiring)
            try require(code == 0, message(code))
            if mach_absolute_time() >= deadline {
                if condition() { break }
                let reason = Stall.reason(running: engine.isRunning, trial: trial,
                                          ready: ready.load(ordering: .acquiring),
                                          received: count.load(ordering: .acquiring))
                throw NeiroError.output("Trial \(trial) timed out. \(reason.rawValue)")
            }
            usleep(110)
        }
        let code = failure.load(ordering: .acquiring)
        try require(code == 0, message(code))
    }

    private func message(_ code: Int) -> String {
        switch code {
        case 1: "Unexpected MIDI packet"
        case 2: "MIDI packet refused"
        case 3: "No new attack within the observation window"
        case 4: "Backing changed before the packet or too close to the end of the window"
        case 5: "Missing output timestamp or unexpected frame count"
        default: "Audio or MIDI error"
        }
    }
}
