// SPDX-License-Identifier: MIT
// Standalone macOS peer for Scripts/compare-sf2.sh. No audio device is started.
import AVFAudio
import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

private let slot = 76_800 // 1600 ms at 48 kHz

private struct Event {
    let frame: Int
    let status, data1, data2: UInt8
}

private struct Patch: Equatable {
    let msb, lsb, program: UInt8

    init(_ events: ArraySlice<Event>) throws {
        let programs = events.filter { $0.status & 0xf0 == 0xc0 }
        guard programs.count == 1, let change = programs.first else {
            throw Failure("Expected one program change per slot.")
        }
        let drums = change.status & 15 == 9
        let variation = events.first { $0.status & 0xf0 == 0xb0 && $0.data1 == 0 }?.data2 ?? 0
        msb = drums ? 0x78 : 0x79
        lsb = drums ? 0 : variation
        program = change.data1
    }
}

private struct Batch {
    let patch: Patch
    let start: Int
    var end: Int
    var events: [Event]
}

private func batches(_ file: String) throws -> [Batch] {
    let text = try String(contentsOfFile: file, encoding: .utf8)
    var events = [Event]()
    var previous = 0
    for line in text.split(separator: "\n") {
        let columns = line.split(separator: " ")
        guard columns.count == 4, let frame = Int(columns[0]), frame >= previous,
              let status = UInt8(columns[1]), let a = UInt8(columns[2]), a <= 127,
              let b = UInt8(columns[3]), b <= 127, events.last?.status != 0 else {
            throw Failure("Invalid event list.")
        }
        events.append(Event(frame: frame, status: status, data1: a, data2: b))
        previous = frame
    }
    guard let last = events.popLast(), last.status == 0, last.frame > 0,
          last.frame.isMultiple(of: slot), last.frame / slot <= 128,
          let finalMessage = events.last, finalMessage.frame < last.frame else {
        throw Failure("Expected a final frame after 1...128 slots.")
    }
    var result = [Batch]()
    var i = 0
    for start in stride(from: 0, to: last.frame, by: slot) {
        let first = i
        let end = start + slot
        while i < events.count && events[i].frame < end { i += 1 }
        let slice = events[first..<i]
        let patch = try Patch(slice)
        if result.last?.patch == patch {
            result[result.count - 1].events.append(contentsOf: slice)
            result[result.count - 1].end = end
        } else {
            result.append(Batch(patch: patch, start: start, end: end, events: Array(slice)))
        }
    }
    return result
}

// Load each new patch into a fresh, stopped graph. Changing the instrument
// of a running sampler made some offline sweeps unreliable. Consecutive
// strikes on one patch (e.g. the drum kit) share the same sampler.
private func render(_ batch: Batch, bank: URL, into sink: FileHandle) throws {
    let block: AVAudioFrameCount = 64
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else {
        throw Failure("Cannot allocate stereo buffer.")
    }
    let engine = AVAudioEngine()
    let sampler = AVAudioUnitSampler()
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
    engine.attach(sampler)
    engine.connect(sampler, to: engine.mainMixerNode, format: format)
    let patch = batch.patch
    do {
        try sampler.loadSoundBankInstrument(at: bank, program: patch.program,
                                            bankMSB: patch.msb, bankLSB: patch.lsb)
    } catch {
        let address = patch.msb == 0x78 ? 128 : Int(patch.lsb)
        throw Failure("Cannot load SF2 \(address):\(patch.program). \(error)")
    }
    engine.prepare()
    try engine.start()
    defer { engine.stop() }
    // Prime the offline graph before the first CC. Starting a fresh sampler
    // and sending controls before any render can leave its initial level in effect.
    guard try engine.renderOffline(block, to: pcm) == .success, pcm.frameLength == block else {
        throw Failure("Cannot prime the offline sampler.")
    }

    var position = batch.start
    var interleaved = [Float]()
    interleaved.reserveCapacity(8192)
    func flush() throws {
        try interleaved.withUnsafeBytes { try sink.write(contentsOf: Data($0)) }
        interleaved.removeAll(keepingCapacity: true)
    }
    func advance(to frame: Int) throws {
        while position < frame {
            let n = min(Int(block), frame - position)
            let status = try engine.renderOffline(AVAudioFrameCount(n), to: pcm)
            guard status == .success, pcm.frameLength == n, let channels = pcm.floatChannelData else {
                throw Failure("Incomplete render at frame \(position).")
            }
            for i in 0..<n {
                interleaved.append(channels[0][i])
                interleaved.append(channels[1][i])
            }
            position += n
            if interleaved.count >= 8192 { try flush() }
        }
    }
    for e in batch.events {
        try advance(to: e.frame)
        if e.frame > batch.start, e.frame.isMultiple(of: slot),
           e.status & 0xf0 == 0xb0, e.data1 == 120 {
            sampler.reset()
        }
        switch e.status & 0xf0 {
        case 0xc0: continue
        case 0xb0 where e.data1 == 0 || e.data1 == 32: continue
        case 0x80, 0x90, 0xb0, 0xe0: sampler.sendMIDIEvent(e.status, data1: e.data1, data2: e.data2)
        default: throw Failure("Unsupported status byte \(e.status).")
        }
    }
    try advance(to: batch.end)
    if !interleaved.isEmpty { try flush() }
}

@main private enum AppleSampler {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 4 else { throw Failure("Expected a bank, event list and output path.") }
            let bank = URL(fileURLWithPath: args[1])
            let plan = try batches(args[2])
            let output = URL(fileURLWithPath: args[3])
            try Data().write(to: output, options: .withoutOverwriting)
            let sink = try FileHandle(forWritingTo: output)
            defer { try? sink.close() }
            for batch in plan {
                try autoreleasepool { try render(batch, bank: bank, into: sink) }
            }
        } catch {
            FileHandle.standardError.write(Data("Sampler: \(error)\n".utf8))
            exit(1)
        }
    }
}
