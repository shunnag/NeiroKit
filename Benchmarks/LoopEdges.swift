// SPDX-License-Identifier: MIT
import Darwin

// Exercise the production 32-tap interpolator without a device or a host.
// The shell driver creates the sine fixture, builds this client against
// both engines and compares their per-case counts and sample hashes.
@main
enum LoopEdges {
    private enum Segment: String, CaseIterable {
        case interior, attack, loopStart, loopEnd, narrow, firstPass, tail

        var length: Int {
            switch self {
            case .narrow: 31
            case .firstPass: 12
            default: 160
            }
        }

        var loop: Bool { self != .attack && self != .tail }
        var wrapped: Bool { loop && self != .firstPass }

        func start(_ end: Double, _ step: Double, _ n: Int) -> Double {
            switch self {
            case .interior: 112
            case .attack: 0
            case .loopStart, .narrow: 80
            case .loopEnd, .firstPass, .tail: end - 1 - Double(n - 1) * step
            }
        }
    }

    private static let phases = 512
    private static let rounds = 24

    // Compare every frame and final cursor with scalar interpolation
    // outside the timed loop. Guard both ends of an unaligned output.
    private static func check(_ bank: borrowing Bank, _ layer: Layer, _ segment: Segment, _ base: Double,
                              _ filter: Resampler, _ step: Double, _ n: Int,
                              _ output: UnsafeMutablePointer<Float>, _ scratch: UnsafeMutablePointer<Float>) -> UInt64 {
        var processor = Unfiltered(), hash: UInt64 = 0
        for phase in 0..<phases {
            var first = base + Double(phase) / Double(phases), cursor = first
            output[-1] = 123
            output[n] = 456
            let ok = filter.span(bank, layer, &cursor, step, segment.loop, segment.wrapped, output, n,
                                 scratch: scratch, processor: &processor)
            precondition(ok)
            precondition(output[-1] == 123 && output[n] == 456)
            for i in 0..<n {
                let value = filter.sample(bank, layer, first, segment.loop, segment.wrapped)
                precondition(output[i].bitPattern == value.bitPattern)
                hash = (hash ^ UInt64(value.bitPattern)) &* 1_099_511_628_211
                first += step
            }
            precondition(cursor == first)
        }
        return hash
    }

    @inline(never)
    private static func batch(_ bank: borrowing Bank, _ layer: Layer, _ segment: Segment, _ base: Double,
                              _ filter: Resampler, _ step: Double, _ n: Int,
                              _ output: UnsafeMutablePointer<Float>, _ scratch: UnsafeMutablePointer<Float>) -> UInt64 {
        var sum: UInt64 = 0, processor = Unfiltered()
        for phase in 0..<phases {
            var p = base + Double(phase) / Double(phases)
            let ok = filter.span(bank, layer, &p, step, segment.loop, segment.wrapped, output, n,
                                 scratch: scratch, processor: &processor)
            precondition(ok)
            sum &+= UInt64(output[(phase &* 31) % n].bitPattern) ^ p.bitPattern
        }
        return sum
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, let fixture = openBank(args[1], nil, 0) else { exit(2) }
        defer { freeBank(fixture) }
        var bank = UnsafePointer<Bank>(fixture).pointee
        let tone = bank.presets[0].regions[0]
        precondition(tone.length >= 320 && bank.low == nil)
        let storage = Storage()
        defer { withExtendedLifetime(storage) {} }
        let decoded = try! storage.allocate(Float.self, count: 320)
        bank.decode(start: tone.poolOffset, count: 320, into: decoded)
        let low = try! storage.allocate(UInt8.self, count: tone.poolOffset + 320)
        for i in 0..<(tone.poolOffset + 320) { low[i] = UInt8(truncatingIfNeeded: i * 79 + 1) }
        let output = try! storage.allocate(Float.self, count: 66) + 1
        let scratch = try! storage.allocate(Float.self, count: Resampler.scratchCount)
        let layer = try! storage.make(1) { Region() }
        layer.pointee.poolOffset = tone.poolOffset
        layer.pointee.length = 320
        layer.pointee.loopBegin = 80
        var filter = Resampler(Tables.shared!.kernels)
        var info = mach_timebase_info_data_t()
        _ = mach_timebase_info(&info)
        let calls = phases * rounds
        let scale = Double(info.numer) / Double(info.denom) / Double(calls)

        for source in ["prepared", "mapped16", "mapped24"] {
            layer.pointee.pcm = source == "prepared" ? UnsafePointer(decoded) : nil
            // For 24-bit input, synthesize a low byte for every sine point.
            bank.low = source == "mapped24" ? UnsafePointer(low) : nil
            for segment in Segment.allCases {
                layer.pointee.loopEnd = layer.pointee.loopBegin + segment.length
                let end = Double(segment.loop ? layer.pointee.loopEnd : layer.pointee.length)
                for step in [0.275, 0.721, 1, 1.41875] {
                    filter.setStride(step)
                    let n = min(64, Int(Double(segment.length - 1) / step))
                    let start = segment.start(end, step, n)
                    let hash = check(bank, layer, segment, start, filter, step, n, output, scratch)
                    let warm = batch(bank, layer, segment, start, filter, step, n, output, scratch)
                    var sum: UInt64 = 0
                    let cpu = threadNS()
                    let before = mach_absolute_time()
                    for _ in 0..<rounds {
                        sum &+= batch(bank, layer, segment, start, filter, step, n, output, scratch)
                    }
                    let wall = Double(mach_absolute_time() - before) * scale
                    let used = Double(threadNS() - cpu) / Double(calls)
                    precondition(sum == warm &* UInt64(rounds))
                    print("\(args[2]),\(args[3]),\(source),\(segment.rawValue),\(step),\(n),\(calls)," +
                          "\(String(hash, radix: 16)),\(used),\(wall)")
                }
            }
        }
    }
}
