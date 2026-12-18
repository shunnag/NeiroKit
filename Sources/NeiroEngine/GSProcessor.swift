// SPDX-License-Identifier: MIT
import Darwin

// State for the shared SC-88Pro insertion bus. The audio thread owns the
// filters, no class references are retained by an individual program.
struct GSProcessor {
    typealias Pair = SIMD2<Double>
    private let rate: Double
    private let corners: FilterCorners
    private let curves: XGCurves
    private let gs: GSCurves
    private let bands: UnsafeMutableBufferPointer<StereoSection>
    private var count = 0
    private var post = SIMD4<UInt8>(0, 64, 0, 64)
    private var postLow = StereoSection(), postHigh = StereoSection()
    private var code: UInt16 = 0
    private var p = SIMD32<UInt8>()
    private var gain = Pair(repeating: 1)
    private var vocal: VowelFilter
    private var amp = GSDrive(), ampB = GSDrive()
    private var drive = 1.0, amount = 0.0
    private var enhancer = StereoSection()
    private var stagePan = Pair(repeating: 1), secondPan = Pair(repeating: 1)
    private var active = false
    private var ring = Phase(), ringMix = 0.0
    private var compress = false, distort = false, wah = false, echo = false
    private var dynamics = Dynamics()
    private var sweep = GSSweep(), sweepB = GSSweep()
    private var rotor: GSRotor
    private var chorus: GSChorus, chorusB: GSChorus
    private var delay: GSDelay
    private var room: GSRoom
    private var pitch: GSPitch
    private var location: GSLocation
    private var loFi = GSLoFi()

    var generatesNoise: Bool { code == 0x0173 && loFi.noisy }

    init(_ rate: Double, _ corners: FilterCorners, _ curves: XGCurves,
         _ history: UnsafeMutableBufferPointer<SIMD2<Float>>, _ storage: Storage) throws {
        self.rate = rate
        self.corners = corners
        self.curves = curves
        gs = try GSCurves(rate, storage)
        bands = try storage.buffer(repeating: StereoSection(), count: 8)
        vocal = VowelFilter(rate)
        rotor = GSRotor(rate, history)
        // A single reserved ring also supports two simultaneous stages.
        // Group A reserves 1.486 s. The head covers up to 165 ms (pitch)
        // and the rest covers the one-second delay at every sample rate.
        let cut = history.count / 7
        let head = UnsafeMutableBufferPointer(rebasing: history[..<cut])
        let rest = UnsafeMutableBufferPointer(rebasing: history[cut...])
        chorus = GSChorus(head)
        chorusB = GSChorus(rest)
        delay = GSDelay(rate, rest)
        room = GSRoom(rate, history)
        pitch = GSPitch(rate, head)
        location = GSLocation(rate, history)
    }

    mutating func clear() {
        active = false
        for i in 0..<count { bands[i].clear() }
        if code == 0x0500 { for i in 0..<count { bands[i + 4].clear() } }
        postLow.clear()
        postHigh.clear()
        amp.clear()
        ampB.clear()
        enhancer.clear()
        vocal.clear()
        dynamics.clear()
        sweep.clear()
        sweepB.clear()
        rotor.clear()
        chorus.clear()
        chorusB.clear()
        delay.clear()
        room.clear()
        pitch.clear()
        location.clear()
        loFi.clear()
    }

    mutating func advance(_ frames: Int) {
        switch code {
        case 0x0120, 0x0121, 0x0125, 0x0126: sweep.advance(frames)
        case 0x0122, 0x020c, 0x0300: rotor.advance(frames)
        case 0x0123, 0x0124, 0x0140...0x0144: chorus.advance(frames)
        case 0x0151: delay.advance(frames)
        case 0x0160, 0x0161: pitch.advance(frames)
        case 0x0170, 0x0171: location.advance(frames)
        case 0x0200...0x020b:
            if code >= 0x0209 { chorus.advance(frames) }
            if !endsWithDelay { chorusB.advance(frames) }
        case 0x0400...0x0406:
            chorus.advance(frames)
            if code == 0x0402 || code == 0x0404 || code == 0x0406 { sweep.advance(frames) }
            if code == 0x0406 { sweepB.advance(frames) }
        case 0x0500:
            ring.advance(frames)
            pitch.advance(frames)
            sweep.advance(frames)
        case 0x1100...0x1102:
            chorus.advance(frames)
            if code == 0x1102 { chorusB.advance(frames) }
        case 0x1104...0x1108:
            if code >= 0x1107 { sweep.advance(frames) }
            if code == 0x1104 || code == 0x1107 { rotor.advance(frames) }
            else { sweepB.advance(frames) }
        default: break
        }
    }

    var drained: Bool {
        for i in 0..<count where !bands[i].drained { return false }
        if code == 0x0500 {
            for i in 0..<count where !bands[i + 4].drained { return false }
        }
        return postLow.drained && postHigh.drained && amp.drained && ampB.drained &&
            enhancer.drained && vocal.drained && dynamics.settled &&
            sweep.drained && sweepB.drained && rotor.drained && chorus.drained && chorusB.drained &&
            delay.drained && room.drained &&
            pitch.drained && location.drained && loFi.drained
    }

    // Mono insertion returns bypass master pan. They need their own delays
    // for the same two GS shelves used on the other parts, before summing.
    mutating func postEQ(_ settings: SIMD4<UInt8>) {
        if settings == post { return }
        post = settings
        postLow = StereoSection(.lowShelf, corner: corners[post[0] == 0 ? 20 : 26],
                                gain: Int(post[1]) - 64)
        postHigh = StereoSection(.highShelf, corner: corners[post[2] == 0 ? 61 : 62],
                                 gain: Int(post[3]) - 64)
    }

    mutating func returnEQ(_ input: SIMD2<Float>) -> SIMD2<Float> {
        if post[1] == 64 && post[3] == 64 { return input }
        var x = Pair(input)
        if post[1] != 64 { x = postLow.step(x) }
        if post[3] != 64 { x = postHigh.step(x) }
        return SIMD2<Float>(x)
    }

    private func q(_ value: UInt8) -> Double {
        switch value {
        case 0: return 0.5
        case 1: return 1
        case 2: return 2
        case 3: return 4
        default: return 9
        }
    }

    private mutating func band(_ shape: StereoSection.Shape, _ frequency: Double,
                               _ address: Int, _ width: Double = 0.7071067811865476) {
        let gain = Int(p[address]) - 64
        if gain == 0 { return }
        bands[count] = StereoSection(shape, corner: frequency, gain: gain, q: width)
        count += 1
    }

    private mutating func middleEQ(_ i: Int) {
        band(.lowShelf, corners[14], i)
        band(.peak, gs.eq(p[i + 1]), i + 3, q(p[i + 2]))
        band(.highShelf, corners[52], i + 4)
    }

    private mutating func equalizer() {
        count = 0
        switch code {
        case 0x0100:
            band(.lowShelf, corners[p[3] == 0 ? 20 : 26], 4)
            band(.peak, gs.eq(p[7]), 9, q(p[8]))
            band(.peak, gs.eq(p[10]), 12, q(p[11]))
            band(.highShelf, corners[p[5] == 0 ? 46 : 52], 6)
        case 0x0101:
            let bandIndex = SIMD8<UInt8>(0, 3, 6, 7, 9, 11, 12, 15)
            for i in 0..<8 { band(.peak, gs.cutoff(bandIndex[i] * 8), i + 3, q(p[11])) }
        case 0x020c, 0x0300: middleEQ(5)
        case 0x0500:
            // Three of the eight EQ sections capture the attack layers
            // with fresh state but exactly the same coefficients.
            middleEQ(5)
            for i in 0..<count { bands[i + 4] = bands[i] }
        case 0x0400, 0x0402:
            if p[13] != 0 {
                band(.lowShelf, corners[14], 11)
                band(.highShelf, corners[52], 12)
            }
        case 0x0401, 0x0405: middleEQ(12)
        case 0x0403: middleEQ(7)
        case 0x0404: middleEQ(9)
        case 0x0406, 0x1100...0x1108: return
        default:
            if p[0x13] != 0 { band(.lowShelf, corners[14], 0x13) }
            if p[0x14] != 0 { band(.highShelf, corners[52], 0x14) }
        }
    }

    // Equal-power mono pan normalized to unity per lane at center.
    private func pan(_ v: UInt8) -> Pair {
        if v == 64 { return Pair(repeating: 1) }
        if v <= 1 { return Pair(1.4142135623730951, 0) }
        if v == 127 { return Pair(0, 1.4142135623730951) }
        let x = Double(Int(v) - 64) / 63
        return Pair(sqrt(1 - x), sqrt(1 + x))
    }

    private func toneChanged(_ old: SIMD32<UInt8>) -> Bool {
        let region: ClosedRange<Int>
        switch code {
        case 0x0100, 0x0101: region = 3...12
        case 0x020c, 0x0300, 0x0500: region = 5...9
        case 0x0400, 0x0402: region = 11...13
        case 0x0401, 0x0405: region = 12...16
        case 0x0403: region = 7...11
        case 0x0404: region = 9...13
        case 0x0406, 0x1100...0x1108: return false
        default: region = 0x13...0x14
        }
        for i in region where p[i] != old[i] { return true }
        return false
    }

    mutating func configure(_ code: UInt16, _ parameters: SIMD32<UInt8>, mono: Bool, reset: Bool) {
        let old = p
        self.code = code
        p = parameters
        let panned = mono && code < 0x0200 && code != 0x0170 && code != 0x0171
        gain = (panned ? pan(p[0x15]) : .init(repeating: 1)) * (Double(p[0x16]) / 127)
        if reset || toneChanged(old) { equalizer() }
        switch code {
        case 0x0102, 0x0206...0x0208, 0x0406:
            drive = exp2(Double(p[3]) * (5.0 / 127))
            amount = Double(p[4]) / 127
            if reset { enhancer = StereoSection(.highPass, corner: corners[39]) }
            if code == 0x0406 { configureRhodes(reset, old) }
            else if code != 0x0102 { configurePair(reset) }
        case 0x0103:
            vocal.configure(vowel: Int(p[5]), speed: 1 + Int(p[6] >> 3),
                            drive: p[4] == 1 ? Int(p[3]) : 0, level: 64, corners, curves,
                            sounding: !reset && active)
        case 0x0110, 0x0111:
            amp.configure(p[3], hard: code == 0x0111, model: p[4], enabled: p[5] != 0, gs, reset: reset)
        case 0x0200...0x0205, 0x0209...0x020b:
            configurePair(reset)
        case 0x020c, 0x0300:
            amp.configure(p[3], hard: false, model: 0, enabled: false, gs, reset: reset)
            if p[4] == 0 { amp.clear() }
            rotor.configure(p, rate, reset: reset, start: 10, speed: 19)
        case 0x0400...0x0405:
            configureGuitar(reset)
        case 0x0500:
            configureKeyboard(reset)
        case 0x1100...0x1108:
            configureParallel(reset)
        case 0x0120, 0x0121, 0x0125, 0x0126:
            sweep.configure(code, p, gs, curves, rate, reset: reset)
        case 0x0122:
            rotor.configure(p, rate, reset: reset)
        case 0x0123, 0x0124, 0x0140...0x0144:
            chorus.configure(code, p, gs, rate, reset: reset)
        case 0x0150...0x0154, 0x0157:
            delay.configure(code, p, gs, reset: reset)
        case 0x0155:
            room.configure(p, gs)
        case 0x0160, 0x0161:
            pitch.configure(code, p, reset: reset)
        case 0x0170, 0x0171:
            location.configure(code, p, rate, reset: reset)
        case 0x0172, 0x0173:
            let update = reset || p[3] != old[3] || p[4] != old[4] || p[5] != old[5]
            loFi.configure(code, p, gs, rate, updateFilters: update)
        case 0x0130, 0x0131:
            dynamics.configureGS(limiter: code == 0x0131, a: p[3], b: p[4], c: p[5],
                                 post: p[code == 0x0131 ? 6 : 5], curves: curves)
        default: break
        }
    }

    mutating func process(_ input: SIMD2<Float>, generate: Bool, attack: SIMD2<Float>) -> SIMD2<Float> {
        active = true
        var x = Pair(input)
        switch code {
        case 0x0102, 0x0206...0x0208, 0x0406:
            // Add the high band's nonlinear residual to its dry stereo path.
            let high = enhancer.step(x) * drive
            let harmonic = high - high / (1 + high * high).squareRoot()
            x += harmonic * (amount / drive)
            if code == 0x0406 { x = rhodes(x) }
            else if code != 0x0102 { x = endPair(x) }
        case 0x0103:
            x = vocal.process(x)
        case 0x0110, 0x0111:
            x = amp.process(x.x)
        case 0x0200...0x0205:
            x = endPair(amp.process(x.x) * stagePan)
        case 0x0209...0x020b:
            x = endPair(chorus.process(x))
        case 0x020c, 0x0300:
            if p[4] != 0 { x = amp.process(x.x) }
            for i in 0..<count { x = bands[i].step(x) }
            return SIMD2<Float>(rotor.process(x) * gain)
        case 0x0400...0x0405: return SIMD2<Float>(guitar(x) * gain)
        case 0x0500: return SIMD2<Float>(keyboard(x, Pair(attack)) * gain)
        case 0x1100...0x1108:
            x = parallel(x)
        case 0x0120: x = sweep.phaser(x)
        case 0x0121: x = sweep.wah(x)
        case 0x0122: x = rotor.process(x)
        case 0x0123, 0x0124, 0x0140...0x0144: x = chorus.process(x)
        case 0x0150...0x0154, 0x0157: x = delay.process(x)
        case 0x0155: x = room.process(x)
        case 0x0160, 0x0161: x = pitch.process(x, attack: Pair(attack))
        case 0x0170, 0x0171: x = location.process(x)
        case 0x0172, 0x0173: x = loFi.process(x, generate: generate)
        case 0x0125, 0x0126: x = sweep.level(x, pan: code == 0x0126)
        case 0x0130, 0x0131: x = dynamics.process(x, stereo: false)
        default: break
        }
        for i in 0..<count { x = bands[i].step(x) }
        return SIMD2<Float>(x * gain)
    }
}

extension GSProcessor {
    private var endsWithDelay: Bool {
        switch code {
        case 0x0202, 0x0205, 0x0208...0x020a: return true
        default: return false
        }
    }

    private mutating func configurePair(_ reset: Bool) {
        if code < 0x0206 {
            amp.configure(p[3], hard: code >= 0x0203, model: p[5], enabled: p[6] != 0, gs, reset: reset)
            stagePan = pan(p[4])
        } else if code >= 0x0209 {
            chorus.stage(flange: code == 0x020a, preDelay: p[3], speed: p[4], depth: p[5],
                         fb: p[6], mix: p[7], rate: rate, reset: reset)
        }
        if endsWithDelay {
            delay.stage(time: p[8], fb: p[9], hf: p[10], mix: p[12], gs)
        } else {
            let flange = code == 0x0201 || code == 0x0204 || code == 0x0207 || code == 0x020b
            chorusB.stage(flange: flange, preDelay: p[8], speed: p[9], depth: p[10],
                          fb: p[11], mix: p[12], rate: rate, reset: reset)
        }
    }

    private mutating func endPair(_ x: Pair) -> Pair {
        endsWithDelay ? delay.process(x) : chorusB.process(x)
    }
}

// In parallel programs Part Pan is the send to the two processors.
// Their return pans remain independent of the original part positions.
extension GSProcessor {
    private mutating func configureParallel(_ reset: Bool) {
        stagePan = pan(p[0x12]) * (Double(p[0x13]) * (0.7071067811865476 / 127))
        secondPan = pan(p[0x14]) * (Double(p[0x15]) * (0.7071067811865476 / 127))
        if code <= 0x1102 {
            chorus.stage(flange: code == 0x1101, preDelay: p[3], speed: p[4], depth: p[5],
                         fb: p[6], mix: p[7], rate: rate, reset: reset, mono: true)
        } else if code <= 0x1106 {
            amp.configure(p[4], hard: p[3] != 0, model: p[5], enabled: p[6] != 0, gs, reset: reset)
        } else {
            sweep.configure(0x0120, p, gs, curves, rate, reset: reset)
        }
        switch code {
        case 0x1100, 0x1101:
            delay.stage(time: p[8], fb: p[9], hf: p[10], mix: p[12], gs)
        case 0x1102:
            chorusB.stage(flange: true, preDelay: p[8], speed: p[9], depth: p[10],
                          fb: p[11], mix: p[12], rate: rate, reset: reset, mono: true)
        case 0x1103:
            ampB.configure(p[9], hard: p[8] != 0, model: p[10], enabled: p[11] != 0, gs, reset: reset)
        case 0x1104, 0x1107:
            rotor.configure(p, rate, reset: reset, start: 8, speed: 17)
        default:
            sweepB.configure(code == 0x1105 ? 0x0120 : 0x0121, p, gs, curves, rate, reset: reset, start: 8)
        }
    }

    private mutating func parallel(_ x: Pair) -> Pair {
        let left = Pair(repeating: x.x), right = Pair(repeating: x.y)
        let a, b: Pair
        switch code {
        case 0x1100...0x1102: a = chorus.process(left)
        case 0x1103...0x1106: a = amp.process(x.x)
        default: a = sweep.phaser(left)
        }
        switch code {
        case 0x1100, 0x1101: b = delay.process(right)
        case 0x1102: b = chorusB.process(right)
        case 0x1103: b = ampB.process(x.y)
        case 0x1104, 0x1107: b = rotor.process(right)
        case 0x1105: b = sweepB.phaser(right)
        default: b = sweepB.wah(right)
        }
        return a * stagePan + b * secondPan
    }
}

// Instrument-specific series. Stage offsets here are DT1 addresses,
// not the numbers shown in brackets on the panel.
extension GSProcessor {
    private mutating func configureGuitar(_ reset: Bool) {
        let wahFirst = code == 0x0402 || code == 0x0404
        let clean = code == 0x0403 || code == 0x0404
        let withEQ = code == 0x0401 || code == 0x0405
        compress = !wahFirst && p[6] != 0
        if compress {
            dynamics.configureGS(limiter: false, a: p[3], b: p[4], c: 0, post: 0, curves: curves)
            amount = Double(p[5]) / 127
        } else {
            dynamics.clear()
        }
        wah = wahFirst && p[code == 0x0404 ? 8 : 6] != 0
        if wahFirst {
            // The manual pedal has no LFO or envelope follower.
            var wahPatch = SIMD32<UInt8>()
            wahPatch[3] = p[3]
            wahPatch[5] = p[4]
            wahPatch[6] = p[5]
            if code == 0x0404 {
                wahPatch[7] = p[6]
                wahPatch[8] = p[7]
            }
            sweep.configure(0x0121, wahPatch, gs, curves, rate, reset: reset, rate2: true)
            if !wah { sweep.clear() }
        }
        distort = !clean && p[withEQ ? 11 : 13] != 0
        if distort {
            amp.configure(p[8], hard: p[7] == 1, model: p[9], enabled: p[10] != 0, gs, reset: reset)
        } else {
            amp.clear()
        }
        let i = withEQ ? 17 : code == 0x0403 ? 12 : 14
        let flange = p[i] != 0
        chorus.stage(flange: flange, preDelay: flange ? 16 : 64, speed: p[i+1], depth: p[i+2],
                     fb: p[i+3], mix: p[i+4], rate: rate, reset: reset, mono: true, additive: true)
        echo = !withEQ
        if code == 0x0403 {
            delay.stage(time: p[17], fb: p[18], hf: p[19], mix: p[20], gs, additive: true)
        } else if echo {
            delay.stage(time: p[19], fb: p[20], hf: 127, mix: p[21], gs, additive: true)
        }
    }

    private mutating func guitar(_ input: Pair) -> Pair {
        var x = input
        if compress { x = dynamics.process(x, stereo: false) * amount }
        if wah { x = sweep.wah(x) }
        else if code == 0x0402 || code == 0x0404 { sweep.advance(1) }
        if distort { x = amp.process(x.x) }
        for i in 0..<count { x = bands[i].step(x) }
        x = chorus.process(x)
        return echo ? delay.process(x) : x
    }

    private mutating func configureRhodes(_ reset: Bool, _ old: SIMD32<UInt8>) {
        sweep.configure(0x0120, p, gs, curves, rate, reset: reset, start: 5, rate2: true)
        chorus.stage(flange: p[10] != 0, preDelay: p[12], speed: p[13], depth: p[14],
                     fb: p[15], mix: p[16], rate: rate, reset: reset, additive: true,
                     lowPass: p[11] >= 120 ? 0 : gs.cutoff(p[11]), updateFilter: p[11] != old[11])
        sweepB.configure(0x0125, p, gs, curves, rate, reset: reset, start: 18, rate2: true)
    }

    private mutating func rhodes(_ input: Pair) -> Pair {
        let x = chorus.process(sweep.phaser(input, summed: true))
        if p[21] != 0 { return sweepB.level(x, pan: p[17] != 0) }
        sweepB.advance(1)
        return x
    }

    private mutating func configureKeyboard(_ reset: Bool) {
        if reset { ring = Phase() }
        // The ring modulator's frequency is given only as 0...127.
        let frequency = 5 * exp2(Double(p[3]) / 12)
        ring.set(min(frequency, rate * 0.45), rate)
        ringMix = Double(p[4]) / 127
        var shift = SIMD32<UInt8>()
        shift[3] = p[10]
        shift[4] = p[11]
        shift[5] = 64
        shift[7] = p[12]
        shift[8] = 64
        shift[0x12] = p[13]
        pitch.configure(0x0161, shift, reset: reset)
        sweep.configure(0x0120, p, gs, curves, rate, reset: reset, start: 14, rate2: true)
        delay.stage(time: p[19], fb: p[20], hf: 127, mix: p[21], gs, additive: true)
    }

    private mutating func keyboard(_ input: Pair, _ attack: Pair) -> Pair {
        let scale = 1 - ringMix + ringMix * ring.sine()
        var x = input * scale, onset = attack * scale
        ring.advance(1)
        for i in 0..<count {
            x = bands[i].step(x)
            onset = bands[i + 4].step(onset)
        }
        x = pitch.process(x, attack: onset)
        x = sweep.phaser(x, summed: true)
        return delay.process(x)
    }
}
