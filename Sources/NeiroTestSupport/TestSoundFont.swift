// SPDX-License-Identifier: MIT
import Foundation

/// Small, original SF2 fixture for tests. No audio hardware or input files needed.
/// At note 69, bank 0 programs 0 and 1 produce 440 Hz and 880 Hz. Bank 128
/// program 0 uses the untransposed instrument. The source peak is 16384 / 32768.
public enum TestSoundFont {
    private static let defaultName = "Neiro Sine"

    /// Generates the original "Neiro Sine" fixture, including one looped sample.
    public static func data() -> Data {
        data(name: defaultName)
    }

    /// Sets the INFO/INAM bank title. Use short, distinct printable ASCII names
    /// for exact round trips. The presets and samples are independent of the name.
    public static func data(name: String) -> Data {
        data(name: name, exclusiveHats: false)
    }

    // The percussion benchmark needs a kit in which an open hi-hat can
    // be stopped by a closed or pedal hi-hat. Keep the general fixture
    // unchanged for comparisons with older versions.
    static func data(name: String, exclusiveHats: Bool) -> Data {
        var info = Data("INFO".utf8)
        info.chunk("ifil", Data([2, 0, 4, 0]))
        info.chunk("isng", Data("EMU8000\0".utf8))
        info.chunk("INAM", bankTitle(name))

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
            generators.words(41, bank == 128 && exclusiveHats ? 1 : 0) // instrument
        }
        presets.nameField("EOP")
        presets.words(0, 0, bags.count / 4)
        presets.append(Data(count: 12))
        bags.words(generators.count / 4, 0)
        generators.words(0, 0)

        var instruments = Data(), zones = Data(), settings = Data()
        instruments.nameField("Oscillator")
        instruments.word(0)
        func addZone(_ key: Int? = nil, choke: Bool = false) {
            zones.words(settings.count / 4, 0)
            if let key { settings.words(43, key | (key << 8)) }
            // Use the SF2 default delay on the pedal to exercise live
            // trimming. Other keys retain an instant volume onset.
            let delay = key == 44 ? -12000 : -32768
            settings.words(33, delay, 34, -32768, 35, -32768, 38, -7200, 54, 1)
            if choke { settings.words(57, 1) }
            settings.words(53, 0)
        }
        addZone()
        if exclusiveHats {
            instruments.nameField("Hat group")
            instruments.word(1)
            addZone(38)
            // The pedal also triggers a layer outside the exclusive group.
            addZone(44)
            for key in [42, 44, 46] { addZone(key, choke: true) }
        }
        instruments.nameField("EOI")
        instruments.word(zones.count / 4)
        zones.words(settings.count / 4, 0)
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
        try write(to: url, name: defaultName)
    }

    /// Writes the same bytes as data(name:) to a new file.
    public static func write(to url: URL, name: String) throws {
        try data(name: name).write(to: url, options: .withoutOverwriting)
    }

    // SF2 2.04 §5.3 counts the one or two NULs inside the 256-byte limit.
    // Escape each non-printable or non-ASCII scalar as one indivisible unit.
    private static func bankTitle(_ name: String) -> Data {
        var title = Data()
        for scalar in name.unicodeScalars {
            if title.count == 255 { break }
            if (0x20...0x7e).contains(scalar.value) {
                title.append(UInt8(scalar.value))
            } else {
                let escape = "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
                guard title.count + escape.utf8.count <= 255 else { break }
                title.append(contentsOf: escape.utf8)
            }
        }
        // The reader discards trailing spaces. Don't produce an unnamed bank.
        while title.last == 0x20 { title.removeLast() }
        if title.isEmpty { title = Data(defaultName.utf8) }
        title.append(0)
        if !title.count.isMultiple(of: 2) { title.append(0) }
        return title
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
