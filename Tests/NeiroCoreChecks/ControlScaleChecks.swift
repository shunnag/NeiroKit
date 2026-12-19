// SPDX-License-Identifier: MIT

// Inspect generator values before the effects, envelope and sample
// interpolator introduce phase or rounding differences.
enum ControlScaleChecks {
    static func run(_ tone: Tone, _ storage: Storage) {
        let layer = try! storage.make(1) { tone.pointee.regions[0] }
        let rate = 48_000.0
        let tables = Tables.shared!
        var voice = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
        var ch = Channel()
        layer.pointee.gen[.chorus] = 300
        layer.pointee.gen[.reverb] = 100
        layer.pointee.gen[.vibLFOPitch] = 0
        layer.pointee.gen[.fineTune] = 0
        layer.pointee.gen[.coarseTune] = 0
        layer.pointee.gen[.rootKey] = 69
        layer.pointee.correction = 0
        layer.pointee.defaultMask = 0x3ff
        voice.start(ch, tone: tone, layer: layer, part: 0, key: 69, sampleKey: 69,
                    velocity: 127, serial: 1, rate: rate)
        var checks = 0
        for profile in 0..<3 {
            ch.gsPart = profile == 1
            ch.xgPart = profile == 2
            for value in 0...127 {
                ch.cc[1] = value
                ch.cc[91] = value
                ch.cc[93] = 127 - value
                ch.cc[94] = value
                ch.aftertouch = value
                for mask in [ControlChanges.all, ControlChanges.sends | ControlChanges.vibrato] {
                    voice.update(ch, rate, initial: false, fields: mask)
                    let cc = Float(value)
                    precondition(voice.reverbSend == (100 + 200 * cc / 128) / 1_000)
                    precondition(voice.chorusSend == (300 + 200 * (127 - cc) / 128) / 1_000)
                    precondition(voice.delaySend == cc / 127)
                    let expected = profile == 0 ? cc * 100 / 128 : cc / 127 * (profile == 1 ? 10 : 50)
                    precondition(voice.pitchVibrato == expected)
                    checks += 1
                }
            }
        }

        ch = Channel()
        layer.pointee.defaultMask = 0
        for op: UInt16 in [0x81, 0x82, 0x90, 0xdb, 0xdd, 10, 13] {
            for direction: UInt16 in [0, 0x100] {
                for amountSource in [false, true] {
                    let src = op | direction
                    let mod = Modulator(source: amountSource ? 0x0c8b : src,
                                        destination: UInt16(Generator.fineTune.rawValue),
                                        amount: 128, amountSource: amountSource ? src : 0, transform: 0)
                    layer.pointee.setModulators(try! storage.copy([mod]))
                    for value in 0...127 {
                        if op == 10 { ch.pressure[69] = value }
                        else if op == 13 { ch.aftertouch = value }
                        else { ch.cc[Int(op & 127)] = value }
                        voice.update(ch, rate, initial: false)
                        precondition(voice.cents == Double(direction == 0 ? value : 127 - value))
                        checks += 1
                    }
                }
            }
        }
        print("Verified \(checks) linear controller and pressure values")
    }
}
