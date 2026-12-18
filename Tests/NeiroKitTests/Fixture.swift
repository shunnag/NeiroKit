// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit

extension Data {
    mutating func le<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func word(_ value: Int) { le(UInt16(truncatingIfNeeded: value)) }
    mutating func ascii(_ value: String, width: Int) {
        append(contentsOf: value.utf8.prefix(width))
        append(Data(count: Swift.max(0, width - value.utf8.count)))
    }

    static func chunk(_ name: String, _ contents: Data) -> Data {
        var data = Data(name.utf8)
        data.le(UInt32(contents.count))
        data.append(contents)
        if !contents.count.isMultiple(of: 2) { data.append(0) }
        return data
    }
}

/// Two mathematical waveforms and a minimal SF2 hierarchy, synthesized in memory.
/// Neither test data nor CI needs an external instrument bank.
enum Fixture {
    typealias Generator = (Int, Int)
    struct Zone {
        var generators: [Generator]
        var modulators: [[Int]] = []
    }
    struct Patch {
        let name: String
        let bank: Int
        let program: Int
        var zones: [Zone]
    }

    static let base: [Generator] = [(33, -32768), (34, -32768), (35, -32768), (38, -7200), (54, 1)]
    static let piano = Patch(name: "Test Sine", bank: 0, program: 0, zones: [Zone(generators: [(41, 0)])])
    static let high = Patch(name: "Octave", bank: 0, program: 1, zones: [Zone(generators: [(51, 12), (41, 0)])])
    static let drum = Patch(name: "Test Drum", bank: 128, program: 0, zones: [Zone(generators: [(41, 0)])])

    static func sf2(depth: Int = 16, cycles: Int = 1, opposed: Bool = false,
                    patches: [Patch] = [piano, high, drum],
                    zones: [Zone] = [Zone(generators: base + [(53, 0)])]) -> Data {
        var info = Data("INFO".utf8)
        info.append(.chunk("ifil", Data([2, 0, 4, 0])))
        info.append(.chunk("isng", Data("EMU8000\0".utf8)))
        info.append(.chunk("INAM", Data("Neiro Test\0".utf8)))

        var smpl = Data(), sm24 = Data(), shdr = Data()
        for n in 1...2 {
            let start = smpl.count / 2
            for i in 0..<100 {
                let harmonic = opposed && n == 2 ? -1 : n
                let x = sin(2 * Double.pi * Double(harmonic * i * cycles) / 100.0)
                smpl.le(Int16((x * 24000).rounded()))
                sm24.append(UInt8(i + 10))
            }
            smpl.append(Data(count: 46 * 2))
            sm24.append(Data(count: 46))
            shdr.ascii("Wave \(n)", width: 20)
            for value in [start, start + 100, start, start + 100, 44000] { shdr.le(UInt32(value)) }
            shdr.append(contentsOf: [69, 0, 0, 0, 1, 0])
        }
        shdr.ascii("EOS", width: 46)
        var sdta = Data("sdta".utf8) + Data.chunk("smpl", smpl)
        if depth == 24 { sdta.append(.chunk("sm24", sm24)) }

        func table(_ zones: [Zone], preset: Bool) -> Data {
            var bags = Data(), mods = Data(), gens = Data()
            for z in zones + [Zone(generators: [])] {
                bags.word(gens.count / 4)
                bags.word(mods.count / 10)
                for (op, value) in z.generators { gens.word(op); gens.word(value) }
                for modulator in z.modulators { for value in modulator { mods.word(value) } }
            }
            gens.append(Data(count: 4))
            mods.append(Data(count: 10))
            var result = Data.chunk(preset ? "pbag" : "ibag", bags)
            result.append(.chunk(preset ? "pmod" : "imod", mods))
            result.append(.chunk(preset ? "pgen" : "igen", gens))
            return result
        }
        var pdta = Data("pdta".utf8), phdr = Data()
        var index = 0
        for patch in patches + [Patch(name: "EOP", bank: 0, program: 0, zones: [])] {
            phdr.ascii(patch.name, width: 20)
            phdr.word(patch.program)
            phdr.word(patch.bank)
            phdr.word(index)
            phdr.append(Data(count: 12))
            index += patch.zones.count
        }
        pdta.append(.chunk("phdr", phdr))
        pdta.append(table(patches.flatMap(\.zones), preset: true))
        var inst = Data()
        inst.ascii("Instrument", width: 20)
        inst.word(0)
        inst.ascii("EOI", width: 20)
        inst.word(zones.count)
        pdta.append(.chunk("inst", inst))
        pdta.append(table(zones, preset: false))
        pdta.append(.chunk("shdr", shdr))
        var body = Data("sfbk".utf8)
        for contents in [info, sdta, pdta] { body.append(.chunk("LIST", contents)) }
        return .chunk("RIFF", body)
    }

    static func withFile<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    static func bank(_ data: Data = sf2()) throws -> SoundFont {
        // The read-only mapping keeps the original inode alive after unlink.
        try withFile(data) { try SoundFont(url: $0) }
    }

    static func synth(_ data: Data = sf2(), polyphony: Int = 16) throws -> Synthesizer {
        try Synthesizer(soundFont: bank(data), sampleRate: 44000, polyphony: polyphony)
    }
}

func peak(_ samples: [Float], channel: Int = 0) -> Float {
    stride(from: channel, to: samples.count, by: 2).reduce(Float(0)) { max($0, abs(samples[$1])) }
}

func frequency(_ samples: [Float], rate: Int = 44000) -> Double {
    let crosses = stride(from: 2, to: samples.count, by: 2).filter { samples[$0 - 2] <= 0 && samples[$0] > 0 }
    guard let first = crosses.first, let last = crosses.last, last > first else { return 0 }
    return Double(2 * rate * (crosses.count - 1)) / Double(last - first)
}
