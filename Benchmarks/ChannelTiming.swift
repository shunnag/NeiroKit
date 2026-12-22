// SPDX-License-Identifier: MIT
import Darwin
import Foundation
import NeiroKit

private struct DataSet {
    let instructions: [UInt8]
    init(_ n: Int) {
        var m = [UInt8]()
        for i in 0..<n {
            m += [0x90, UInt8(39 + i * 7 % 53), 92]
        }
        instructions = m
    }
}

private struct Trace {
    var send = [UInt64]()
    var total = [UInt64]()
    var late = 0, over = 0, both = 0
    var cpu: UInt64 = 0
    var initial = -1
    var fingerprint: UInt64 = 14695981039346656037
    let ticks: Double
    init(_ n: Int) {
        send.reserveCapacity(n)
        total.reserveCapacity(n)
        var info = mach_timebase_info_data_t()
        precondition(mach_timebase_info(&info) == KERN_SUCCESS)
        ticks = Double(info.numer) / Double(info.denom) / 1e3
    }

    mutating func record(_ mid: UInt64, _ end: UInt64, _ used: UInt64,
                         _ pcm: UnsafeMutableBufferPointer<Float>) {
        send.append(mid)
        total.append(end)
        cpu += used
        let a = Double(end) * ticks > 64e6 / 96_000
        let b = Double(used) * 0.001 > 64e6 / 96_000
        if a { late += 1 }
        if b { over += 1 }
        if a && b { both += 1 }
        let start = pcm.firstIndex { $0 != 0 }.map { $0 / 2 } ?? -1
        if send.count == 1 { initial = start }
        precondition(start == initial)
        for v in pcm {
            precondition(v.isFinite)
            fingerprint = (fingerprint ^ UInt64(v.bitPattern)) &* 1099511628211
        }
    }

    func columns() -> String {
        let first = send.sorted(), last = total.sorted()
        let n = send.count
        let stats = [first[(n-1)/2], first[(n*99-1)/100], last[(n-1)/2], last[(n*99-1)/100], last[n-1]]
        return (stats.map { String(Double($0) * ticks) } +
                [String(Double(cpu) * 1e-3 / Double(n)), String(late), String(over),
                 String(both), String(initial), String(fingerprint, radix: 16)]).joined(separator: ",")
    }
}

@main enum ChannelTiming {
    static let usage = "Usage: Scripts/benchmark-batches.sh [--trials 100..100000] [--bank file.sf2]"

    static func read() throws {
        var options = CommandLine.arguments.dropFirst().makeIterator()
        var trialCount: Int?, bank: URL?
        while let arg = options.next() {
            switch arg {
            case "--trials":
                guard trialCount == nil, let value = options.next(),
                      let count = Int(value), (100...100_000).contains(count) else {
                    throw NeiroError.output(usage)
                }
                trialCount = count
            case "--bank":
                guard bank == nil, let path = options.next() else { throw NeiroError.output(usage) }
                bank = URL(fileURLWithPath: path)
            case "--help":
                print(usage)
                return
            default:
                throw NeiroError.output(usage)
            }
        }
        let n = trialCount ?? 4_000
        let url = bank ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        if bank == nil { try TestSoundFont.data().write(to: url, options: .withoutOverwriting) }
        defer { if bank == nil { try? FileManager.default.removeItem(at: url) } }
        let font = try SoundFont(url: url)
        let prepared = try font.preparing([.init(bank: 0, program: 0)])
        let pcm = UnsafeMutableBufferPointer<Float>.allocate(capacity: 128)
        let tail = UnsafeMutableBufferPointer<Float>.allocate(capacity: 128)
        defer { pcm.deallocate(); tail.deallocate() }
        let live = try LiveInstrument(prepared: prepared, sampleRate: 96_000, polyphony: 128,
                                      trimDefaultDelay: true, configuration: .init(profile: .gm))
        print("keys,batch,trials,send50,send99,all50,all99,max,avgCPU,late,over,both,firstFrame,hash")
        for keys in [1, 2, 3, 8, 24, 48] {
            let score = DataSet(keys)
            var one = Trace(n), many = Trace(n)
            score.instructions.withUnsafeBufferPointer { input in
                // Warm up both paths, then alternate the sending order.
                for i in -64..<n {
                    for slot in 0...1 {
                        live.panic()
                        live.render(into: tail, at: 1)
                        let batched = (i & 1) == slot
                        let cpu = threadNS()
                        let t = mach_absolute_time()
                        if batched {
                            precondition(live.sendChannelMessages(input, at: 1))
                        } else {
                            for j in stride(from: 0, to: input.count, by: 3) {
                                precondition(live.send(input[j], input[j+1], input[j+2], at: 1))
                            }
                        }
                        let mid = mach_absolute_time() - t
                        live.render(into: pcm, at: 1)
                        let elapsed = mach_absolute_time() - t
                        let used = threadNS() - cpu
                        if i >= 0 {
                            if batched { many.record(mid, elapsed, used, pcm) }
                            else { one.record(mid, elapsed, used, pcm) }
                        }
                    }
                }
            }
            precondition(one.fingerprint == many.fingerprint && one.initial == many.initial && live.overruns == 0)
            print("\(keys),0,\(n),\(one.columns())")
            print("\(keys),1,\(n),\(many.columns())")
        }
    }

    static func main() {
        do { try read() }
        catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
