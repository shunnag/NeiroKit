// SPDX-License-Identifier: MIT
// Local measurement of tests 14, 17, 18 and 22 in S. Christian Collins' v3.1 sequence.
// No input files, recordings or renderer outputs are bundled with the tool.
import Accelerate
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import NeiroKit

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let rate = 48_000
private typealias Stereo = SIMD2<Double>
private typealias Window = (_ first: Int, _ count: Int) throws -> [Stereo]

// Consume both streams sequentially. Seeking inside compressed recordings or
// starting the synth mid-song could change the position or controller state.
private func playing(_ renderer: MIDIRenderer) -> Window {
    var buffer = [Float](repeating: 0, count: 8192)
    return { first, count in
        var samples = [Stereo]()
        samples.reserveCapacity(count)
        while renderer.position < first + count {
            let start = renderer.position
            let n = buffer.withUnsafeMutableBufferPointer { ptr in
                let length = min(ptr.count, 2 * (first + count - start))
                return renderer.render(into: UnsafeMutableBufferPointer(rebasing: ptr[..<length]))
            }
            guard n > 0 else { throw Failure("MIDI ended before the last measurement") }
            for i in min(n, max(0, first - start))..<n {
                samples.append(Stereo(Double(buffer[i * 2]), Double(buffer[i * 2 + 1])))
            }
        }
        guard samples.count == count else { throw Failure("Unexpected renderer position") }
        return samples
    }
}

private func reading(_ file: AVAudioFile) throws -> Window {
    let format = file.processingFormat
    guard format.sampleRate == Double(rate), format.channelCount == 2, !format.isInterleaved,
          format.commonFormat == .pcmFormatFloat32,
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
        throw Failure("Provide a 48 kHz stereo reference")
    }
    guard file.length >= AVAudioFramePosition(300_235 * 48) else {
        throw Failure("The reference must include the full sequence through test 22")
    }
    var position = 0
    return { first, count in
        var samples = [Stereo]()
        samples.reserveCapacity(count)
        while position < first + count {
            let request = min(Int(pcm.frameCapacity), first + count - position)
            try file.read(into: pcm, frameCount: AVAudioFrameCount(request))
            let n = Int(pcm.frameLength)
            guard n > 0, let channels = pcm.floatChannelData else {
                throw Failure("Reference ended before the last measurement")
            }
            for i in min(n, max(0, first - position))..<n {
                samples.append(Stereo(Double(channels[0][i]), Double(channels[1][i])))
            }
            position += n
        }
        guard samples.count == count else { throw Failure("Unexpected recording position") }
        return samples
    }
}

private func centroid(_ samples: [Stereo]) throws -> Double {
    let size = 16_384
    guard samples.count > 1 && samples.count <= size,
          let transform = vDSP_DFT_zop_CreateSetupD(nil, vDSP_Length(size), .FORWARD) else {
        throw Failure("Cannot prepare spectrum")
    }
    defer { vDSP_DFT_DestroySetupD(transform) }
    var signal = [Double](repeating: 0, count: size)
    var real = signal, imaginary = signal
    let zero = signal
    for (i, x) in samples.enumerated() {
        let window = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(samples.count - 1))
        signal[i] = (x[0] + x[1]) * 0.5 * window
    }
    vDSP_DFT_ExecuteD(transform, signal, zero, &real, &imaginary)
    var weighted = 0.0, power = 0.0
    for k in 0...(size / 2) {
        let p = real[k] * real[k] + imaginary[k] * imaginary[k]
        power += p
        weighted += Double(k) * p
    }
    let frequency = (weighted / power) * Double(rate) / Double(size)
    guard frequency.isFinite && frequency > 0 else { throw Failure("No usable spectrum") }
    return frequency
}

private func rms(_ samples: [Stereo]) throws -> Stereo {
    var sum = Stereo.zero
    for x in samples { sum += x * x }
    let value = (sum / Double(samples.count)).squareRoot()
    guard value[0].isFinite && value[1].isFinite, value.max() > 0 else {
        throw Failure("Silent or invalid reference step")
    }
    return value
}

private struct Response {
    // Within each sequence, normalize the spectrum by the hardest note and
    // level by the loudest channel. Overall playback gain then cancels out.
    var cutoff = [[Double]]()
    var pan = [[Stereo]]()

    init(read: Window) throws {
        for test in 0..<5 {
            var series = [Double]()
            for step in 0..<8 {
                let startMS = 128_500 + 6000 * test + 500 * step
                let window = try read((startMS + 40) * 48, 205 * 48)
                series.append(try centroid(window))
            }
            cutoff.append(series.map { $0 / series[0] })
        }
        for test in 0..<6 {
            var series = [Stereo]()
            var peak = 0.0
            for step in 0..<9 {
                let startMS = 266_000 + 6000 * test + 500 * step
                let window = try read((startMS + 60) * 48, 175 * 48)
                let levels = try rms(window)
                peak = max(peak, levels.max())
                series.append(levels)
            }
            pan.append(series.map { $0 / peak })
        }
    }

    func mismatch(_ index: Int) -> Double {
        zip(pan[index], pan[index + 1]).map { a, b in
            max(abs(a[0] - b[0]), abs(a[1] - b[1]))
        }.max() ?? 0
    }

    func compare(with reference: Response) {
        let groups = ["A", "B", "C", "D", "E", "F"]
        print("test,series,step,channel,neiro,reference,delta")
        var sum = 0.0, count = 0
        for i in cutoff.indices {
            for k in cutoff[i].indices {
                let a = cutoff[i][k], b = reference.cutoff[i][k]
                print("14,\(groups[i]),\(k),mono,\(a),\(b),\(a - b)")
                sum += abs(a - b)
                count += 1
            }
        }
        log(String(format: "14 A–E, mean absolute difference in relative spectral centroid: %.4f pp",
                   100 * sum / Double(count)))
        for i in pan.indices {
            for k in pan[i].indices {
                for c in 0...1 {
                    let a = pan[i][k][c], b = reference.pan[i][k][c]
                    let side = c == 0 ? "left" : "right"
                    print("22,\(groups[i]),\(k),\(side),\(a),\(b),\(a - b)")
                }
            }
            if i % 2 == 0 {
                let label = groups[i] + "/" + groups[i + 1]
                log(String(format: "22 \(label), maximum internal vs CC10 RMS difference: %.4f (reference %.4f)",
                           mismatch(i), reference.mismatch(i)))
            }
        }
    }
}

// The fixed v3.1 pattern strikes the same sound four times. A changes
// the instrument send, B changes the MIDI controller and C changes both.
// Measure the tail while the key is still down. The sample has already
// ended, so the player's Note Off behavior does not enter either window.
private struct EffectResponse {
    private static let startsMS = [171_500, 181_000, 190_500, 201_000, 210_500, 220_000]
    private static let names = ["stereo", "side", "at955ms", "at1275ms"]
    private var levels = [SIMD4<Double>]()

    private static func power(_ samples: [Stereo]) throws -> Stereo {
        var stereo = 0.0, side = 0.0
        for x in samples {
            stereo += (x.x * x.x + x.y * x.y) * 0.5
            let diff = (x.x - x.y) * 0.5
            side += diff * diff
        }
        let mean = Stereo(stereo, side) / Double(samples.count)
        guard mean.x.isFinite && mean.y.isFinite else { throw Failure("Non-finite effect window") }
        return mean
    }

    init(read: Window) throws {
        for group in Self.startsMS {
            var dry = 0.0
            for step in 0..<4 {
                let start = group + 2_000 * step
                func measure(_ ms: Int, _ end: Int) throws -> Stereo {
                    try Self.power(read((start + ms) * 48, (end - ms) * 48))
                }
                let early = try measure(45, 590)
                let a = try measure(870, 1040), b = try measure(1150, 1400)
                if step == 0 {
                    guard early.x > 0 else { throw Failure("Silent effect reference") }
                    dry = early.x
                }
                // Normalize each group to its own zero-send strike. Clip
                // the display floor only, including exact digital silence.
                func relative(_ energy: Double) -> Double {
                    10 * log10(max(1e-14, energy / dry))
                }
                levels.append(SIMD4(relative(early.x), relative(early.y), relative(a.x), relative(b.x)))
            }
        }
    }

    func check() throws {
        let side = 10 * log10(0.1) // Left is twice right in the test tone.
        guard levels.count == 24, levels.allSatisfy({
            abs($0.x) < 1e-7 && abs($0.y - side) < 1e-7 && abs($0.z) < 1e-7 && abs($0.w) < 1e-7
        }) else { throw Failure("Effect windows or side normalization failed") }
    }

    func compare(with reference: EffectResponse) {
        print("test,series,step,metric,neiro_db,reference_db,delta_db")
        for (i, local) in levels.enumerated() {
            let test = i < 12 ? 17 : 18, series = ["A", "B", "C"][(i / 4) % 3]
            for (k, metric) in Self.names.enumerated() {
                let other = reference.levels[i][k]
                print("\(test),\(series),\(i % 4),\(metric),\(local[k]),\(other),\(local[k] - other)")
            }
        }
    }
}

private func log(_ value: String) {
    FileHandle.standardError.write(Data((value + "\n").utf8))
}

private func validate(_ url: URL, _ digest: String) throws {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard hash == digest else {
        throw Failure("The measurement windows require the original v3.1 \(url.pathExtension) file")
    }
}

@main private enum Main {
    private static func check() throws {
        let samples: Window = { first, n in
            (0..<n).map { i in
                let x = 0.5 * sin(2 * Double.pi * 1000 * Double(first + i) / Double(rate))
                return Stereo(x, x * 0.5)
            }
        }
        let hz = try centroid(samples(0, 205 * 48))
        let a = try Response(read: samples)
        guard abs(hz - 1000) < 0.001, a.cutoff.count == 5, a.pan.count == 6,
              a.cutoff.joined().allSatisfy({ abs($0 - 1) < 1e-7 }),
              a.pan.joined().allSatisfy({ abs($0[0] - 1) < 1e-7 && abs($0[1] - 0.5) < 1e-7 }),
              a.mismatch(4) < 1e-7 else { throw Failure("Tone check failed") }
        try EffectResponse(read: samples).check()
        log("Checked 1 kHz centroid, half-amplitude right channel and normalization.")
    }

    private static func run() throws {
        var args = CommandLine.arguments
        if args.count == 2 && args[1] == "--self-test" { return try check() }
        let effects = args.dropFirst().first == "--effects"
        if effects { args.remove(at: 1) }
        guard args.count == 4 else {
            throw Failure("Usage: response [--effects] sf_spec_test.sf2 sf_spec_test.mid reference.flac | --self-test")
        }
        let bank = URL(fileURLWithPath: args[1])
        let sequence = URL(fileURLWithPath: args[2])
        try validate(bank, "07260275995c51824527fcf655d3c9545fb909e6452b806d9678a2de5cdd6c54")
        try validate(sequence, "53995f9ab0ebec98ace9721da37e2c1488e10ebf88bdaf7dc3657d87545c712e")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[3]),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let renderer = try MIDIRenderer(file: MIDIFile(contentsOf: sequence), soundFont: SoundFont(url: bank),
                                        sampleRate: rate, configuration: .init(profile: .automatic))
        if effects {
            let reference = try EffectResponse(read: reading(file))
            let local = try EffectResponse(read: playing(renderer))
            local.compare(with: reference)
        } else {
            let reference = try Response(read: reading(file))
            let local = try Response(read: playing(renderer))
            local.compare(with: reference)
        }
    }

    static func main() {
        do { try run() }
        catch {
            log("response: \(error)")
            exit(1)
        }
    }
}
