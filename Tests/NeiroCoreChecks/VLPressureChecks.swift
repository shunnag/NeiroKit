// SPDX-License-Identifier: MIT

enum VLPressureChecks {
    // Compare pressure on its own with the same arithmetic in the full
    // effects loop. Exercise interrupted ramps, changes to/from other
    // effects, explicit zero and the shorter tail of a touch envelope.
    static func run() {
        let band = MonoSection(b0: 1.1, b1: 0.1, b2: -0.05, a1: 0.25, a2: -0.1)
        var checked = 0
        var a = [Float](repeating: 0, count: 1024)
        var b = a
        for rate in [8_000.0, 44_100, 48_000, 96_000, 192_000] {
            var fast = VLVoice(), full = VLVoice()
            var ch = Channel()
            ch.xgPart = true
            precondition(ch.vlControls.set(3, 2))
            precondition(ch.vlControls.set(4, 127))
            var age: UInt64 = 0
            for i in 0..<1024 {
                let j = i % 128
                if j == 0 {
                    age = 0
                    fast.start(rate, 83, UInt64(i))
                    full = fast
                }
                let value = (i * 79) % 128
                ch.cc[2] = value
                ch.vlControls.receive(2, value)
                // Turn on one other effect, allow time to fade out,
                // then re-enable it to check phase and filter state.
                for effect in 3...7 {
                    precondition(ch.vlControls.set(3 + effect * 2, 2))
                    let enabled = effect == (i / 128) % 5 + 3 && (18...24).contains(j % 32)
                    precondition(ch.vlControls.set(4 + effect * 2, enabled ? 127 : 64))
                }
                let touch = j < 8 || (64..<80).contains(j)
                precondition(ch.vlControls.system.set(0x10, touch ? 2 : 0))
                precondition(ch.vlControls.system.set(0x13, 0))
                ch.aftertouch = value
                if !(18...24).contains(j % 32) {
                    for starting in [false, true] {
                        let response = ch.vlControls.values(ch, 83 / 127, attack: starting)
                        var expected = SIMD16<Float>()
                        expected[0] = 1 - ch.vlControls.system.breath(ch, 83 / 127, starting)
                        precondition(response == expected)
                    }
                }
                var g = Generators(), h = g
                fast.set(ch, rate, age == 0, &g)
                full.set(ch, rate, age == 0, &h)
                for n in [1, i % 37 + 1, [3, 63, 64, 255, 513, 1024][i % 6]] {
                    for k in 0..<n {
                        a[k] = Float((k * 31 + i) % 65 - 32) / 32
                        b[k] = a[k]
                    }
                    let active = touch && age < ch.vlControls.system.touchFrames(rate)
                    fast.apply(&a, n, age, band)
                    full.applyEffects(&b, n, age, band, touched: active)
                    for k in 0..<n {
                        precondition(a[k].bitPattern == b[k].bitPattern,
                                     "VL pressure mismatch at \(rate) Hz, buffer \(i), frame \(age + UInt64(k))")
                    }
                    checked += n
                    age += UInt64(n)
                }
                if j == 96 { fast.skip(); full.skip() }
            }
        }
        print("Verified \(checked) VL pressure samples against the full effects loop")
    }
}

extension VLPressureChecks {
    static func controllers(_ bank: Bank, _ tone: Tone, _ storage: Storage) {
        let layer = try! storage.make(1) { tone.pointee.regions[0] }
        layer.pointee.gen[.modes] = 1
        layer.pointee.loopBegin = 0
        layer.pointee.loopEnd = layer.pointee.length
        layer.pointee.gen[.modLFOPitch] = 37
        layer.pointee.gen[.modLFOFilter] = 101
        layer.pointee.gen[.modLFODelay] = -32_768
        let expressions = try! storage.make(2) { VLVoice() }
        let custom = Modulator(source: 2, destination: UInt16(Generator.attenuation.rawValue),
                               amount: 240, amountSource: 0x82, transform: 0)
        let routes = try! storage.copy([custom])
        let tables = Tables.shared!
        let band = MonoSection(b0: 1.1, b1: 0.1, b2: -0.05, a1: 0.25, a2: -0.1)
        var checked = 0
        var x = [Float](repeating: 0, count: 64)
        var y = x
        for variant in 0..<512 {
            let rate = [44_100.0, 48_000, 96_000][variant % 3]
            layer.pointee.defaultMask = variant & 1 == 0 ? 0x3ff : 0x1a9
            layer.pointee.filterVelocityLimit = variant & 2 == 0 ? 127 : 64
            layer.pointee.setModulators(variant & 32 == 0 ? .init(start: nil, count: 0) : routes)
            var ch = Channel()
            ch.xgPart = true
            ch.tone.source = .midi
            ch.tone.request = Request(map: Profile.xg, kind: Kind.vl, msb: 97, lsb: 112)
            ch.vl.depth = UInt8((variant * 37) % 128)
            ch.vl.lower = 52
            ch.bend = 6543
            ch[.brightness] = variant % 17 - 8
            ch.cc[67] = variant & 4 == 0 ? 0 : 127
            if variant & 64 != 0 {
                ch.xgControls.set(24, 2)
                ch.xgControls.set(27, 27)
            }
            precondition(ch.vlControls.set(3, 2) && ch.vlControls.set(4, 127))
            if variant & 128 == 0 {
                for (address, value) in [(5, 13), (6, 108), (7, 4), (8, 39)] {
                    precondition(ch.vlControls.set(address, value))
                }
            }
            if variant & 256 != 0 {
                precondition(ch.vlControls.system.set(0x0b, 1))
            }
            precondition(ch.vlControls.system.set(0x10, variant & 8 == 0 ? 0 : 2))
            var fast = Voice(resampler: Resampler(tables.kernels), attenuation: tables.attenuation)
            var full = fast
            fast.start(ch, tone: tone, layer: layer, part: 0, key: 60, sampleKey: 60,
                       velocity: 81, serial: 1, rate: rate, expression: expressions)
            full.start(ch, tone: tone, layer: layer, part: 0, key: 60, sampleKey: 60,
                       velocity: 81, serial: 1, rate: rate, expression: expressions + 1)
            precondition(fast.vl && full.vl)
            for i in 0..<128 {
                let value = i * 87 % 128
                var mask: UInt8
                switch variant < 128 ? i % 3 : i % 13 {
                case 0...2:
                    let cc = [2, 4, 13][i % 3]
                    ch.cc[cc] = value
                    ch.vlControls.receive(cc, value)
                    mask = ControlChanges.auxiliary
                case 3:
                    ch.cc[11] = value
                    mask = ControlChanges.level
                case 4:
                    ch.cc[7] = value
                    mask = ControlChanges.level
                case 5:
                    ch.cc[10] = value
                    mask = ControlChanges.pan
                case 6:
                    ch.cc[91] = value
                    ch.cc[93] = 127 - value
                    ch.cc[94] = value
                    mask = ControlChanges.sends
                case 7:
                    ch.cc[1] = value
                    mask = ControlChanges.vibrato
                case 8:
                    ch.aftertouch = value
                    mask = ControlChanges.vibrato
                case 9:
                    ch[.brightness] = value - 64
                    ch[.resonance] = 63 - value
                    mask = ControlChanges.tone
                case 10:
                    ch.cc[67] = value
                    mask = ControlChanges.tone | ControlChanges.level
                case 11:
                    ch.bend = value * 129
                    mask = ControlChanges.pitch
                default:
                    ch.cc[2] = value
                    ch.vlControls.receive(2, value)
                    ch.cc[1] = 127 - value
                    ch.cc[10] = value
                    ch.cc[11] = value
                    ch[.resonance] = value - 64
                    mask = ControlChanges.auxiliary | ControlChanges.vibrato | ControlChanges.pan |
                        ControlChanges.level | ControlChanges.tone
                }
                if i % 11 == 9 {
                    ch.bend = value * 129
                    ch.cc[11] = 127 - value
                    mask |= ControlChanges.pitch | ControlChanges.level
                }
                // A held note can outlast the current VL program.
                if i == 51 && variant & 16 != 0 { ch.tone = ToneAddress() }
                fast.update(ch, rate, initial: false, fields: mask)
                full.update(ch, rate, initial: false)
                precondition(fast.cents == full.cents && fast.cutoff == full.cutoff && fast.gain == full.gain)
                precondition(fast.q == full.q && fast.pitchVibrato == full.pitchVibrato)
                precondition(fast.left == full.left && fast.right == full.right)
                precondition(fast.reverbSend == full.reverbSend && fast.chorusSend == full.chorusSend &&
                             fast.delaySend == full.delaySend)
                let age = fast.age
                let n = i * 29 % 64 + 1
                for k in 0..<n {
                    x[k] = fast.tick(bank, rate)
                    y[k] = full.tick(bank, rate)
                }
                expressions[0].apply(&x, n, age, band)
                expressions[1].apply(&y, n, age, band)
                for k in 0..<n {
                    precondition(x[k].bitPattern == y[k].bitPattern,
                                 "VL controllers variant \(variant) message \(i) frame \(k)")
                }
                checked += n
            }
        }
        print("Verified \(checked) VL controller samples against full generator updates")
    }
}
