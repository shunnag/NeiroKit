// SPDX-License-Identifier: MIT
import Darwin

struct Voice {
    // Keep the fields inspected while choosing a slot close together.
    var region: Layer?
    var note: UInt64 = 0
    var channel = 0, key = 0
    var volume = Envelope()
    var preset: Tone?
    // The receiving kit can differ from the SF2 preset used by this layer.
    // MIDI drum edits use the former, SF2 exclusive classes the latter.
    var drumPreset: Tone?
    var userSet: Int8 = -1
    var percussion: Bool { drumPreset != nil }
    var age: UInt64 = 0
    var pitchKey = 0, velocity = 0
    var pressed = false, sostenuto = false
    // A new pitch source supersedes a pending filter-only tick. A
    // later cutoff edit must never downgrade a full tick to a filter.
    private enum Refresh: UInt8 { case none, filter, all }
    private var refresh = Refresh.none
    var dirtied: Bool {
        get { refresh != .none }
        set { refresh = newValue ? .all : .none }
    }
    var wrapped = false, steady = false
    // Set at a control tick. Merely entering sustain between two ticks
    // does not mean the final value has reached the filter yet.
    var envelopeHeld = false
    // A full control tick has established the pitch, gain and filter.
    // Any change to their sources invalidates this via dirtied.
    private(set) var filterEnvelopeOnly = false
    private var tremoloOnly = false
    private(set) var hasVolumeLFO = false
    var sampleMode: UInt8 = 0
    var eqIndex: Int16 = -1
    var vl = false, sg = false
    var expression: UnsafeMutablePointer<VLVoice>?
    var drumVelocity: UInt8 = 0
    // Common sample start for layers of this strike. At most 375 frames.
    var sampleLead: UInt16 = 0
    // The two-millisecond seek fade is at most 768 frames at 384 kHz.
    var fadeFrame: UInt16 = 0, fadeLength: UInt16 = 0
    var position = 0.0, stride = 1.0, cents = 0.0
    var left: Float = 0, right: Float = 0, gain: Float = 0, modGain: Float = 1
    var reverbSend: Float = 0, chorusSend: Float = 0, delaySend: Float = 0, dry: Float = 1
    var randomPosition: Float = 0
    private var soundFontGain: Float = 1
    private var extraVolumeLFO: Float = 0
    private(set) var lfoCeiling: Float = .greatestFiniteMagnitude

    var glideCents = 0.0
    var glideStart: UInt64 = 0, glideEnd: UInt64 = 0
    var pitchSweep = XGPitchSweep()
    var drumKey = DrumKey()
    var userEdits = SIMD8<Int8>()
    var roll = SnareRoll()
    private(set) var onsetFrame: UInt32 = 0
    var cutoff: Float = 0, q: Float = 0, filterLFO: Float = 0, filterEnv: Float = 0
    var controlCutoff: Float = 0, controlMod: Float = 0
    var pitchEnv: Float = 0, pitchVibrato: Float = 0, pitchLFO: Float = 0, volumeLFO: Float = 0
    var modulation = Envelope()
    var resampler: Resampler
    let attenuation: UnsafePointer<Float>
    var filter = Filter()
    var vibrato = LFO(), lfo = LFO()
    var gsWave = GSWave()
    var controlLevel: Float = 1

    init(resampler: Resampler, attenuation: UnsafePointer<Float>) {
        self.resampler = resampler
        self.attenuation = attenuation
    }

    // SF2 2.04 generator 26. A modulation attack is convex in
    // cents/centibels. Interpolate the complement of the precomputed
    // attenuation curve. The amplitude envelope stays linear in gain.
    @inline(__always)
    func modulationValue(_ linear: Float) -> Float {
        if modulation.stage != .attack || (pitchEnv == 0 && filterEnv == 0) { return linear }
        let x = linear.clamped(0, 1) * 127
        let i = min(Int(x), 126)
        return (1 - attenuation[i]).plusProduct(attenuation[i] - attenuation[i+1], x - Float(i))
    }

    @inline(__always)
    mutating func off(_ ch: borrowing Channel, _ rate: Double) {
        off(vl ? ch.vlTuning.pitch : ch.xgPitch, rate)
    }

    mutating func off(_ pitch: XGPitchEG, _ rate: Double) {
        if !releasing && !percussion && (age < pitchSweep.end || pitch.data[2] != 64) {
            pitchSweep.release(pitch, rate, age)
            dirtied = true
        }
        volume.finish()
        // Release starts at the current modulation, even mid-attack.
        modulation.level = modulationValue(modulation.level)
        modulation.finish()
        envelopeHeld = false
        if pitchEnv != 0 || filterEnv != 0 { steady = false }
    }

    // A rapid run should never restart or lengthen an earlier fade.
    mutating func endSG(_ frames: Int) {
        pressed = false
        sostenuto = false
        if !releasing || volume.remaining > frames { volume.finish(frames) }
    }

    var releasing: Bool { volume.stage == .release || volume.stage == .done }

    // SF2 source operators have a 7-bit index followed by CC, direction,
    // polarity and curve. Negative concave maps velocity to attenuation.
    @inline(__always)
    private func source(_ op: UInt16, _ ch: Channel) -> Float {
        if op == 0 { return 1 }
        var n: Float, center: Float = 64, top: Float = 127
        if op & 128 != 0 {
            n = Float(ch.cc[Int(op & 127)])
        } else {
            switch op & 127 {
            case 2: n = Float(velocity)
            case 3: n = Float(pitchKey)
            case 10: n = Float(ch.pressure[key])
            case 13: n = Float(ch.aftertouch)
            case 14:
                n = Float(vl ? ch.vlControls.system.bend(ch.bend) : ch.bend)
                top = 16_383
                center = 8192
            case 16: n = Float(ch.bendSemitones).plusProduct(Float(ch.bendCents), 0.01)
            default: return 0
            }
        }
        // SF2 §§8.4.3–4, 8.4.8–9 and 9.5.3: a linear unipolar
        // controller or pressure source has 128 steps. Mirror the MIDI
        // value before scaling, including in the amount-source slot.
        let index = op & 255
        if op < 0x200 && (index >= 128 || index == 10 || index == 13) {
            return (op & 256 == 0 ? n : 127 - n) * (1 / 128)
        }
        let reverse = op & 256 != 0, bipolar = op & 512 != 0
        var x = bipolar ? (n - center) / (n < center ? center : top - center) : n / top
        if reverse { x = bipolar ? -x : 1 - x }
        let a = min(1, abs(x))
        switch op >> 10 {
        case 0: return x
        case 1: return copysignf(concave(a), x)
        case 2: return copysignf(1 - concave(1 - a), x)
        case 3: return bipolar ? (x < 0 ? -1 : 1) : (x < 0.5 ? 0 : 1)
        default: return 0
        }
    }

    @inline(__always)
    private func applying(_ route: Modulator.Route, to input: Float, _ mask: UInt16, _ ch: Channel) -> Float {
        if mask & (1 << route.rawValue) == 0 { return input }
        let m = route.modulator
        if route == .bend && vl && ch.bend < 8192 && ch.vl.lower != 0 {
            // Keep the default SF2 bend route's operation order. Setting a
            // lower limit equal to the RPN range must not move the phase.
            let sensitivity = Float(64 - Int(ch.vl.lower)) / 127
            return input.plusProduct(source(m.source, ch) * sensitivity, Float(m.amount))
        }
        let value: Float
        switch route {
        case .wheel where ch.usesGS || ch.xgPart:
            // The hardware profiles retain their full-scale wheel depth.
            return input.plusProduct(Float(ch.cc[1]) / 127, ch.usesGS ? 10 : 50)
        case .velocity: value = attenuation[velocity]
        case .volume, .expression: value = attenuation[ch.cc[Int(m.source & 127)]]
        default: value = source(m.source, ch) * source(m.amountSource, ch)
        }
        return input.plusProduct(value, Float(m.amount))
    }

    private func generators(_ layer: Layer, _ ch: Channel) -> Generators {
        var g = layer.pointee.gen
        let mask = layer.pointee.defaultMask
        // Preserve SF2 order and rounding. Keep each destination a
        // constant so Swift can retain the partial sums in registers.
        g[.attenuation] = applying(.velocity, to: g[.attenuation], mask, ch)
        if velocity <= layer.pointee.filterVelocityLimit {
            g[.filterCutoff] = applying(.cutoff, to: g[.filterCutoff], mask, ch)
        }
        if !ch.xgPart && !ch.usesGS {
            g[.vibLFOPitch] = applying(.pressure, to: g[.vibLFOPitch], mask, ch)
        }
        if ch.xgControls.defaultWheel && ch.gsControls[4] == 10 {
            g[.vibLFOPitch] = applying(.wheel, to: g[.vibLFOPitch], mask, ch)
        }
        g[.attenuation] = applying(.volume, to: g[.attenuation], mask, ch)
        g[.pan] = applying(.pan, to: g[.pan], mask, ch)
        g[.attenuation] = applying(.expression, to: g[.attenuation], mask, ch)
        g[.reverb] = applying(.reverb, to: g[.reverb], mask, ch)
        g[.chorus] = applying(.chorus, to: g[.chorus], mask, ch)
        g[.fineTune] = applying(.bend, to: g[.fineTune], mask, ch)
        for m in layer.pointee.modulators {
            if m.transform != 0 && m.transform != 2 { continue }
            var value = source(m.source, ch) * source(m.amountSource, ch)
            if m.transform == 2 { value = abs(value) }
            let i = Int(m.destination)
            g.values[i] = g.values[i].plusProduct(value, Float(m.amount))
        }
        return g
    }

    @inline(__always)
    private mutating func tune(_ ch: Channel, _ layer: Layer, _ scale: Float, _ coarse: Float, _ fine: Float) {
        let distance = Float(pitchKey) - layer.pointee.gen[.rootKey]
        let base = Float(layer.pointee.correction).plusProduct(distance, scale.clamped(0, 1200))
        let pitch = base.plusProduct(coarse, 100) + fine + Float((ch.coarse - 64) * 100)
        let notes = vl ? ch.vlTuning.scale : ch.scale
        let tuning = percussion ? Float(Int(drumKey.coarse) * 100 + Int(drumKey.fine)) :
            ch.masterCents + Float(ch.shift * 100) + Float(notes[pitchKey % 12])
        cents = Double(pitch).plusProduct(Double(ch.fine - 8192), 100 / 8192) + Double(tuning)
        // A full sensitivity setting spans a semitone at maximum
        // velocity. Preserve the same offset on pitch-only updates.
        if drumKey.velocityPitch != 0 {
            cents += Double(Int(drumVelocity) * Int(drumKey.velocityPitch)) * (100 / (127 * 16))
        }
        if ch.detuneHz != 0 {
            // GS Pitch Offset Fine and XG Detune are in Hz. Use the
            // transposed note before sample-specific tuning and modulation.
            // Keep the original key as the reference for drum sounds.
            var semitones = Double(pitchKey - 69)
            if !percussion {
                semitones += Double(ch.coarse - 64) + Double(ch.fine - 8192) / 8192
                semitones += Double(tuning) / 100
            }
            let hz = 440 * exp2(semitones / 12)
            cents = cents.plusProduct(1200, log2(max(0.01, 1 + Double(ch.detuneHz) / hz)))
        }
    }

    @inline(__always)
    private mutating func setLevel(_ ch: Channel, _ raw: Float) {
        let amount = ch.cc[67] >= 64 ? raw + 30 : raw
        gain = powf(10, -amount.clamped(0, 1440) / 200)
        soundFontGain = gain
        // Key scaling follows the SF2 volume LFO ceiling. Keep the
        // SoundFont gain used for that ceiling independent of VL edits.
        if vl && ch.vlControls.keyScaling.settings[1] != 64 {
            gain *= ch.vlControls.keyScaling.level(key)
        }
        gain *= Float(drumKey.level) / 127
        if ch.cc[7] == 0 || ch.cc[11] == 0 { gain = 0 }
    }

    @inline(__always)
    private mutating func setPan(_ ch: Channel, _ raw: Float) {
        var pan = raw
        if ch.randomPan || drumKey.pan == 0 {
            pan = pan.plusProduct(randomPosition, 500)
        } else {
            pan = pan.plusProduct(Float(Int(drumKey.pan) - 64), 500 / 63)
        }
        let angle = (pan.clamped(-500, 500) + 500) * 0.00157079632679
        left = cosf(angle)
        right = sinf(angle)
    }

    @inline(__always)
    private mutating func setSends(_ ch: Channel, _ reverb: Float, _ chorus: Float) {
        reverbSend = (reverb / 1000).clamped(0, 1) * (Float(drumKey.reverb) / 127)
        chorusSend = (chorus / 1000).clamped(0, 1) * (Float(drumKey.chorus) / 127)
        delaySend = (Float(ch.cc[94]) / 127) * (Float(drumKey.delay) / 127)
    }

    // Regions precompute dependencies for custom routes at load time.
    // Otherwise preserve the order and rounding of the default routes.
    private mutating func change(_ ch: Channel, _ layer: Layer, _ fields: UInt8) {
        let mask = layer.pointee.defaultMask
        if fields & ControlChanges.pitch != 0 {
            let fine = applying(.bend, to: layer.pointee.gen[.fineTune], mask, ch)
            tune(ch, layer, layer.pointee.gen[.scaleTuning], layer.pointee.gen[.coarseTune], fine)
        }
        if fields & ControlChanges.vibrato != 0 {
            let base = layer.pointee.gen[.vibLFOPitch]
            let depth = ch.xgPart || ch.usesGS ? base : applying(.pressure, to: base, mask, ch)
            pitchVibrato = applying(.wheel, to: depth, mask, ch).plusProduct(Float((ch.modify &+ userEdits)[.vibratoDepth]), 2)
        }
        if fields & ControlChanges.level != 0 {
            let velocity = applying(.velocity, to: layer.pointee.gen[.attenuation], mask, ch)
            let volume = applying(.volume, to: velocity, mask, ch)
            setLevel(ch, applying(.expression, to: volume, mask, ch))
        }
        if fields & ControlChanges.filter != 0 {
            var base = layer.pointee.gen[.filterCutoff]
            if velocity <= layer.pointee.filterVelocityLimit {
                base = applying(.cutoff, to: base, mask, ch)
            }
            let edits = ch.modify &+ userEdits
            cutoff = editedCutoff(base, ch, edits[.brightness])
            q = editedResonance(layer.pointee.gen[.filterQ], edits[.resonance])
        }
        if fields & ControlChanges.pan != 0 {
            setPan(ch, applying(.pan, to: layer.pointee.gen[.pan], mask, ch))
        }
        if fields & ControlChanges.sends != 0 {
            let reverb = applying(.reverb, to: layer.pointee.gen[.reverb], mask, ch)
            let chorus = applying(.chorus, to: layer.pointee.gen[.chorus], mask, ch)
            setSends(ch, reverb, chorus)
        }
    }

    @inline(__always)
    private func editedResonance(_ base: Float, _ resonance: Int) -> Float {
        base.plusProduct(Float(resonance + Int(drumKey.resonance)), 2)
    }

    @inline(__always)
    private func editedCutoff(_ base: Float, _ ch: Channel, _ brightness: Int) -> Float {
        var result = base.plusProduct(Float(brightness + Int(drumKey.cutoff)), 100)
        if drumKey.velocityCutoff != 0 {
            // Map the MU100's signed depth to up to four octaves.
            result += Float(Int(drumVelocity) * Int(drumKey.velocityCutoff)) * (4800 / (127 * 16))
        }
        if ch.cc[67] >= 64 { result -= 1200 }
        if vl {
            if ch.vl.depth != 64 { result -= max(0, ch.vl.filterCents) }
            if ch.vlControls.keyScaling.settings[3] != 64 {
                result -= ch.vlControls.keyScaling.cutoff(key)
            }
        }
        return result
    }

    // Apply the VL pitch and cutoff offsets after the default SF2
    // modulators, in the same order as a full generator update.
    private mutating func changeVL(_ ch: Channel, _ layer: Layer, _ rate: Double,
                                   _ state: UnsafeMutablePointer<VLVoice>) {
        let mask = layer.pointee.defaultMask
        var base = layer.pointee.gen[.filterCutoff]
        if velocity <= layer.pointee.filterVelocityLimit {
            base = applying(.cutoff, to: base, mask, ch)
        }
        let fine = applying(.bend, to: layer.pointee.gen[.fineTune], mask, ch)
        let offsets = state.pointee.update(ch, rate, age <= UInt64(onsetFrame))
        tune(ch, layer, layer.pointee.gen[.scaleTuning], layer.pointee.gen[.coarseTune], fine + offsets.x)
        cutoff = editedCutoff(base + offsets.y, ch, (ch.modify &+ userEdits)[.brightness])
        dirtied = true
    }

    mutating func update(_ ch: Channel, _ rate: Double, initial: Bool, fields: UInt8 = ControlChanges.all) {
        let layer = region!
        if !initial && fields != ControlChanges.all && !ch.hasPartControls &&
            fields & layer.pointee.fullUpdateFor == 0 {
            if !vl || !ch.vlControls.changed {
                // Level, pan and sends go straight to the mixer. A steady
                // source needs no new pitch step or filter coefficients.
                // Moving sources retain the event-aligned control tick.
                if fields & (ControlChanges.pitch | ControlChanges.vibrato) != 0 {
                    dirtied = true
                } else if fields & ControlChanges.filter != 0 {
                    // Bypass transitions clear filter history. Apply the
                    // final coefficients only when rendering the next sample.
                    let fixed = filterEnvelopeOnly || (steady && expression == nil && pitchEnv == 0)
                    if refresh != .all { refresh = fixed ? .filter : .all }
                } else if !steady {
                    dirtied = true
                }
                change(ch, layer, fields)
                return
            }
            if layer.pointee.modulators.isEmpty, let expression {
                // Part controls and custom SF2 routes use a full update.
                // VL can use a controller for pressure at the same time
                // as its regular SF2 destination. Apply both, preserving
                // the order of pitch and cutoff calculations in changeVL.
                let mix = fields & (ControlChanges.vibrato | ControlChanges.level |
                                    ControlChanges.pan | ControlChanges.sends)
                if mix != 0 { change(ch, layer, mix) }
                if fields & ControlChanges.filter != 0 {
                    q = editedResonance(layer.pointee.gen[.filterQ], (ch.modify &+ userEdits)[.resonance])
                }
                // With ordinary CC2 pressure, a volume, pan, wheel or
                // send edit does not change the VL excitation or pitch.
                // Retain the same modulation tick on these events.
                if fields == mix && ch.vlControls.system.usesBreathCC && ch.vlControls.breathOnly {
                    dirtied = true
                } else {
                    changeVL(ch, layer, rate, expression)
                }
                return
            }
        }
        dirtied = true
        var g = generators(layer, ch)
        let bankDepth = g[.modLFOVolume]
        let gs = ch.gsControls.changed ? ch.gsControls.apply(ch, key, &g) : GSModulation()
        gsWave = gs.wave
        let amplitude = ch.xgControls.changed ? ch.xgControls.apply(ch, key, percussion, &g, vl: vl) : gs.gain
        if let expression {
            expression.pointee.set(ch, rate, initial || age <= UInt64(onsetFrame), &g)
        }
        tune(ch, layer, g[.scaleTuning], g[.coarseTune], g[.fineTune])
        // Both inputs are in -64...63, so their sum fits in each signed
        // lane. User edits stay with the voice across program changes.
        let edits = ch.modify &+ userEdits
        pitchVibrato = g[.vibLFOPitch].plusProduct(Float(edits[.vibratoDepth]), 2)
        setLevel(ch, g[.attenuation])
        gain *= amplitude
        g[.filterQ] = editedResonance(g[.filterQ], edits[.resonance])
        g[.vibLFOFrequency] = g[.vibLFOFrequency].plusProduct(Float(edits[.vibratoRate]), 25)
        func timeOffset(_ target: Generator, _ amount: Int, in g: inout Generators) {
            if amount > 0 && g[target] <= -32_768 { g[target] = -12_000 }
            g[target] = g[target].plusProduct(Float(amount), 120)
        }
        timeOffset(.vibLFODelay, edits[.vibratoDelay], in: &g)
        timeOffset(.volAttack, edits[.attackTime] + Int(drumKey.attack), in: &g)
        timeOffset(.volDecay, edits[.decayTime] + Int(drumKey.decay), in: &g)
        timeOffset(.volRelease, edits[.releaseTime] + Int(drumKey.release), in: &g)
        timeOffset(.modAttack, edits[.attackTime] + Int(drumKey.attack), in: &g)
        timeOffset(.modDecay, edits[.decayTime] + Int(drumKey.decay), in: &g)
        timeOffset(.modRelease, edits[.releaseTime] + Int(drumKey.release), in: &g)

        pitchLFO = g[.modLFOPitch]
        pitchEnv = g[.modEnvPitch]
        volumeLFO = bankDepth.clamped(-960, 960)
        extraVolumeLFO = g[.modLFOVolume] - bankDepth
        hasVolumeLFO = volumeLFO != 0 || extraVolumeLFO != 0
        filterEnv = g[.modEnvFilter]
        if vl && ch.vl.depth != 64 {
            // Let a positive envelope open up to the preset cutoff even
            // when the SF2 filter starts at its 13,500-cent ceiling.
            filterEnv += ch.vl.filterCents
        }
        filterLFO = g[.modLFOFilter]
        cutoff = editedCutoff(g[.filterCutoff], ch, edits[.brightness])
        q = g[.filterQ]
        setPan(ch, g[.pan])
        dry = Float(ch.dry) / 127
        setSends(ch, g[.reverb], g[.chorus])
        lfo.setup(rate, g[.modLFODelay], g[.modLFOFrequency], gs.rate2, age)
        vibrato.setup(rate, g[.vibLFODelay], g[.vibLFOFrequency], gs.rate1, age)
        if initial {
            volume.start(rate, g, pitchKey, volume: true)
            onsetFrame = UInt32(clamping: volume.remaining)
            expression?.pointee.onset = UInt64(onsetFrame)
            modulation.start(rate, g, pitchKey, volume: false)
            let pitch = vl ? ch.vlTuning.pitch : ch.xgPitch
            if pitch.data[0] != 64 && !percussion {
                pitchSweep.attack(pitch, rate, onsetFrame)
            }
        } else if !releasing {
            volume.releaseFrames = timeFrames(rate, g[.volRelease])
            modulation.releaseFrames = timeFrames(rate, g[.modRelease])
        }
    }

    mutating func start(_ ch: Channel, tone: Tone, layer: Layer, part: Int,
                        key: Int, sampleKey: Int, velocity: Int, serial: UInt64, rate: Double,
                        expression: UnsafeMutablePointer<VLVoice>? = nil) {
        self = Voice(resampler: resampler, attenuation: attenuation)
        region = layer
        preset = tone
        sampleMode = UInt8(truncatingIfNeeded: Int(layer.pointee.gen[.modes])) & 3
        position = 0
        channel = part
        note = serial
        self.key = key
        userEdits = ch.user.modify
        let forcedKey = Int(layer.pointee.gen[.forcedKey]), forcedVelocity = Int(layer.pointee.gen[.forcedVelocity])
        pitchKey = (0...127).contains(forcedKey) ? forcedKey : (ch.drum == nil ? key : sampleKey)
        self.velocity = (0...127).contains(forcedVelocity) ? forcedVelocity : velocity
        if let kit = ch.drum {
            // Part velocity precedes an SF2 zone’s forced velocity.
            drumVelocity = UInt8(velocity)
            drumPreset = ch.preset
            userSet = Int8(ch.tone.userSet ?? -1)
            drumKey = kit.pointee.settings(ch, key, sampleMode)
        }
        // A kit assignment can change while a sample is still sounding.
        // Use the original drum key even for remapped SF2 percussion.
        if ch.xgPart {
            vl = ch.usesVL
            sg = ch.usesSG
            if vl, let expression {
                self.expression = expression
                expression.pointee.start(rate, velocity, serial)
            }
            if !percussion { eqIndex = Int16(part) }
            else if ch.rhythm >= 2 { eqIndex = Int16(XGVoiceEQ.drum(ch.rhythm - 2, key)) }
        }
        // All layers of a note pan together, including after rewind.
        randomPosition = Float(UInt32(truncatingIfNeeded: serial &* 2_654_435_761) >> 8) / 8_388_608 - 1
        let from = ch.portamentoSource >= 0 ? ch.portamentoSource : ch.lastKey
        if !percussion && from >= 0 && (ch.cc[65] >= 64 || ch.portamentoSource >= 0) {
            glide(Double(from - key) * 100, ch.cc[5], rate)
        }
        pressed = true
        update(ch, rate, initial: true)
        if key == 29 && ch.tone.percussion == .drums && sampleKey != 25 {
            // Without a Note Off the only bounded fallback is a single hit.
            if drumKey.noteOff { roll.start(rate, volume.remaining, modulation.remaining) }
            else { sampleMode = 0 }
        }
    }

    private mutating func glide(_ offset: Double, _ time: Int, _ rate: Double) {
        glideCents = offset
        glideStart = age
        glideEnd = time == 0 ? age : age + UInt64(rate * 0.005 * exp2(Double(time) / 12))
    }

    private var glideRemaining: Double {
        1 - Double(age - glideStart) / Double(glideEnd - glideStart)
    }

    // Reuse the oscillator, envelopes, velocity and filter history of a
    // held note. A second slide can begin before the first one has ended.
    mutating func connect(_ ch: Channel, key: Int, serial: UInt64, time: Int, rate: Double) {
        let from = age < glideEnd ? cents.plusProduct(glideCents, glideRemaining) : cents
        self.key = key
        note = serial
        pressed = true
        if !(0...127).contains(Int(region!.pointee.gen[.forcedKey])) { pitchKey = key }
        update(ch, rate, initial: false)
        glide(from - cents, time, rate)
    }

    @inline(__always)
    func stepForPitch(_ rate: Double, _ pitch: Double) -> Double {
        (Double(region!.pointee.sampleRate) / rate) * exp2(pitch.clamped(-24_000, 24_000) / 1200)
    }

    mutating func control(_ rate: Double, _ level: Float, audible: Bool) {
        if steady && !dirtied {
            if audible && fadeLength != 0 && fadeFrame == 0 { prepareOutput(rate) }
            return
        }
        if refresh == .filter || (filterEnvelopeOnly && !dirtied) {
            controlCutoff = cutoff.plusProduct(filterEnv, modulationValue(level))
            envelopeHeld = modulation.stage == .sustain || modulation.stage == .done
            steady = filterEnv == 0 || envelopeHeld
            refresh = .none
            if audible {
                if fadeLength != 0 && fadeFrame == 0 { prepareOutput(rate) }
                else { filter.configure(rate, controlCutoff, q) }
            }
            return
        }
        // A level-only control tick needs the same oscillator phase
        // as a full update. Pitch and filter settings stay unchanged.
        if tremoloOnly && !dirtied {
            controlMod = lfo.value(age)
            if audible {
                if fadeLength != 0 && fadeFrame == 0 { prepareOutput(rate) }
                else { applyTremolo() }
            }
            return
        }
        let env = modulationValue(level)
        let usesLFO = pitchLFO != 0 || filterLFO != 0 || hasVolumeLFO || gsWave.level2 != 0
        let mod = usesLFO ? lfo.value(age) : 0
        let vib = pitchVibrato != 0 || gsWave.active ? vibrato.value(age) : 0
        var pitch = cents + Double(pitchVibrato * vib)
            + Double(pitchLFO * mod) + Double(pitchEnv * env)
        if age < glideEnd { pitch = pitch.plusProduct(glideCents, glideRemaining) }
        if pitchSweep.end != 0 { pitch += pitchSweep.cents(age) }
        controlCutoff = cutoff.plusProduct(filterEnv, env).plusProduct(filterLFO, mod)
        let moving = expression?.pointee.touch(age, &pitch, &controlCutoff) ?? false
        stride = stepForPitch(rate, pitch)
        controlLevel = 1
        if gsWave.active {
            controlCutoff = controlCutoff.plusProduct(gsWave.cutoff, vib)
            controlLevel = gsWave.tremolo(vib, mod)
        }
        controlMod = mod
        // A sustaining or finished mod envelope is constant until an
        // event changes its routes or releases the voice.
        envelopeHeld = modulation.stage == .sustain || modulation.stage == .done
        let fixedEnvelope = (pitchEnv == 0 && filterEnv == 0) || envelopeHeld
        let fixedControls = !usesLFO && pitchVibrato == 0 && !gsWave.active &&
            age >= glideEnd && age >= pitchSweep.end && !moving
        steady = fixedControls && fixedEnvelope
        tremoloOnly = hasVolumeLFO && pitchLFO == 0 && filterLFO == 0 &&
            pitchVibrato == 0 && pitchEnv == 0 && filterEnv == 0 && !gsWave.active &&
            age >= glideEnd && age >= pitchSweep.end && expression == nil
        filterEnvelopeOnly = fixedControls && pitchEnv == 0 && filterEnv != 0 && expression == nil
        if audible { prepareOutput(rate) }
        dirtied = false
    }

    mutating func prepareOutput(_ rate: Double) {
        resampler.setStride(stride)
        applyTremolo()
        filter.configure(rate, controlCutoff, q)
    }

    @inline(__always)
    mutating func applyTremolo() {
        (modGain, lfoCeiling) = modulationGain(controlMod)
    }

    // A pair can cross a loop or enter filter bypass after a few
    // control ticks. Keep its gain changes local until the pair succeeds.
    @inline(__always)
    mutating func commitTremolo(_ control: Float, gain: Float, ceiling: Float) {
        controlMod = control
        modGain = gain
        lfoCeiling = ceiling
    }

    @inline(__always)
    func modulationGain(_ controlMod: Float) -> (gain: Float, ceiling: Float) {
        var lfoCeiling = Float.greatestFiniteMagnitude
        var modGain = controlLevel
        // The SF2 amplifier can recover attenuation from the source and
        // envelope, but cannot amplify past its unattenuated level. Cap
        // only the audible copy so the envelope keeps its original slope.
        if volumeLFO != 0 {
            let factor = powf(10, (controlMod * volumeLFO) / 200)
            let full = soundFontGain * factor
            if full > 1 { lfoCeiling = 1 / full }
            modGain *= factor
        }
        // An XG AMOD assignment is a separate part control. Enabling it
        // must not change the amount of headroom inside the SoundFont.
        if extraVolumeLFO != 0 {
            modGain *= powf(10, (controlMod * extraVolumeLFO).clamped(-960, 120) / 200)
        }
        return (modGain, lfoCeiling)
    }
}
