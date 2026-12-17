// SPDX-License-Identifier: MIT
import Foundation

/// Small, original SF2 fixture for tests. No audio hardware or input files needed.
/// At note 69, bank 0 programs 0 and 1 produce 440 Hz and 880 Hz. Bank 128
/// program 0 uses the untransposed instrument. The source peak is 16384 / 32768.
public enum TestSoundFont {
    /// Generates the complete RIFF file in memory, including one looped sample.
    public static func data() -> Data {
        var info = Data("INFO".utf8)
        info.chunk("ifil", Data([2, 0, 4, 0]))
        info.chunk("isng", Data("EMU8000\0".utf8))
        info.chunk("INAM", Data("Neiro Sine\0\0".utf8))

        var pcm = Data()
        for i in 0..<400 {
            let sample = sin(2 * Double.pi * Double(i % 100) / 100) * 16_384
            pcm.word(Int(sample.rounded()))
        }
        pcm.append(Data(count: 46 * 2)) // SF2 guard samples
        var sdta = Data("sdta".utf8)
        sdta.chunk("smpl", pcm)

        var presets = Data(), bags = Data(), generators = Data()
        for (name, bank, program, octaves) in [("Sine", 0, 0, 0), ("Octave", 0, 1, 1), ("Drums", 128, 0, 0)] {
            presets.nameField(name)
            presets.words(program, bank, bags.count / 4)
            presets.append(Data(count: 12))
            bags.words(generators.count / 4, 0)
            if octaves != 0 { generators.words(51, octaves * 12) } // coarseTune
            generators.words(41, 0) // instrument
        }
        presets.nameField("EOP")
        presets.words(0, 0, bags.count / 4)
        presets.append(Data(count: 12))
        bags.words(generators.count / 4, 0)
        generators.words(0, 0)

        var instruments = Data(), zones = Data(), settings = Data()
        instruments.nameField("Oscillator")
        instruments.word(0)
        instruments.nameField("EOI")
        instruments.word(1)
        // Instant volume onset, a 15.625 ms release, continuous loop, sample 0.
        settings.words(33, -32768, 34, -32768, 35, -32768, 38, -7200, 54, 1, 53, 0)
        zones.words(0, 0, settings.count / 4, 0)
        settings.words(0, 0)

        var samples = Data()
        samples.nameField("A4")
        for x: UInt32 in [0, 400, 100, 300, 44_000] { samples.dword(x) }
        samples.append(contentsOf: [69, 0])
        samples.words(0, 1)
        samples.nameField("EOS")
        samples.append(Data(count: 26))

        var pdta = Data("pdta".utf8)
        pdta.chunk("phdr", presets)
        pdta.chunk("pbag", bags)
        pdta.chunk("pmod", Data(count: 10))
        pdta.chunk("pgen", generators)
        pdta.chunk("inst", instruments)
        pdta.chunk("ibag", zones)
        pdta.chunk("imod", Data(count: 10))
        pdta.chunk("igen", settings)
        pdta.chunk("shdr", samples)
        var body = Data("sfbk".utf8)
        for list in [info, sdta, pdta] { body.chunk("LIST", list) }
        var file = Data()
        file.chunk("RIFF", body)
        return file
    }

    /// Writes a new test bank. An existing file is never overwritten.
    public static func write(to url: URL) throws {
        try data().write(to: url, options: .withoutOverwriting)
    }
}

private extension Data {
    mutating func word(_ n: Int) {
        Swift.withUnsafeBytes(of: UInt16(truncatingIfNeeded: n).littleEndian) { append(contentsOf: $0) }
    }
    mutating func words(_ values: Int...) {
        for value in values { word(value) }
    }
    mutating func dword(_ n: UInt32) {
        Swift.withUnsafeBytes(of: n.littleEndian) { append(contentsOf: $0) }
    }
    mutating func nameField(_ name: String) {
        append(contentsOf: name.utf8)
        append(Data(count: 20 - name.utf8.count))
    }
    mutating func chunk(_ name: String, _ data: Data) {
        append(contentsOf: name.utf8)
        dword(UInt32(data.count))
        append(data)
        if !data.count.isMultiple(of: 2) { append(0) }
    }
}
