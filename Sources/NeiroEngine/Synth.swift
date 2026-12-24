// SPDX-License-Identifier: MIT
import NeiroCore

struct MIDIStream {
    var running = 0, first = 0
    var pending = false, exclusive = false, overflow = false
    var length = 0
    let sysex: UnsafeMutablePointer<UInt8>
    static let capacity = 2048

    mutating func reset() { self = MIDIStream(sysex: sysex) }
}

struct Module {
    var effects: Effects
    var mix: Mix
    var profile = Profile.auto
    var master: Float = 1, attenuation: Float = 1, pan: Float = 0, tuning: Float = 0
    var transpose = 0
    // XG Master Tune overrides this MIDI Master Tuning value until
    // System On. XGlite only implements the MIDI message.
    var midiTuning: UInt8 = 128

    mutating func reset(_ profile: Int, _ dual: Bool) {
        self.profile = profile
        master = 1
        attenuation = 1
        pan = 0
        tuning = 0
        midiTuning = 128
        transpose = 0
        effects.reset(profile, dual)
    }
}

extension Storage {
    func streams() throws -> UnsafeMutablePointer<MIDIStream> {
        try make(2) { MIDIStream(sysex: try buffer(repeating: UInt8(0), count: MIDIStream.capacity).baseAddress!) }
    }

    func drums(_ count: Int) throws -> Kit {
        try make(count) { DrumSetup(keys: try buffer(repeating: DrumKey(), count: 128).baseAddress!) }
    }
}

struct Synth: BitwiseCopyable {
    let storage: Unmanaged<Storage>
    var mapping: ToneMap
    var bank: Bank { mapping.bank }
    let rate: Double
    var gain: Float = 0.5
    var preferred = Profile.auto, device = 0
    var dual = false, skipping = false
    var mu = MUSettings()
    var vlBoards = XGBoards()
    var sgBoards: XGBoards?
    var userEffects: GSUserEffects
    let channels: UnsafeMutablePointer<Channel>
    let receivers: UnsafeMutablePointer<UInt32>
    let modules: UnsafeMutablePointer<Module>
    let streams: UnsafeMutablePointer<MIDIStream>
    let sharedDrums, localDrums: Kit
    let voiceFilters: UnsafeMutablePointer<XGVoiceFilters>
    let throat: MonoSection
    var voices: VoicePool
    var noteSerial: UInt64 = 0
    var sensing = ActiveSensing()
    let samples, scratch, integerMix: UnsafeMutablePointer<Float>
    #if arch(arm64)
    let pairWindows: UnsafeMutablePointer<PairWindows>?
    #endif

    init(_ bank: Bank, _ rate: Double, _ polyphony: Int, storage: Storage) throws {
        self.storage = .passUnretained(storage)
        self.mapping = try ToneMap(bank, storage)
        userEffects = try GSUserEffects(storage)
        self.rate = rate
        channels = try storage.make(32) { Channel() }
        receivers = try storage.buffer(repeating: UInt32(0), count: 32).baseAddress!
        modules = try storage.allocate(Module.self, count: 2)
        for i in 0..<2 {
            let effects = try Effects(rate: rate, primary: i == 0, storage: storage)
            (modules + i).initialize(to: try Module(effects: effects, mix: Mix(storage: storage)))
        }
        streams = try storage.streams()
        sharedDrums = try storage.drums(4)
        localDrums = try storage.drums(32)
        voices = try VoicePool(polyphony, storage: storage)
        let corners = modules[0].effects.eq.corners
        voiceFilters = try storage.make(1) { try XGVoiceFilters(corners, polyphony, storage) }
        throat = StereoSection(.peak, corner: corners[31], gain: 6, q: 2).mono
        samples = try storage.allocate(Float.self, count: Mix.blockSize * 2)
        #if arch(arm64)
        let lanes = bank.high == nil ? 1 : 2
        if bank.decodedBytes > 0 && polyphony >= PairWindows.threshold {
            pairWindows = try storage.make(1) { try PairWindows(storage) }
        } else {
            pairWindows = nil
        }
        #else
        let lanes = 1
        #endif
        scratch = try storage.allocate(Float.self, count: Resampler.scratchCount * lanes)
        integerMix = try storage.allocate(Float.self, count: Mix.blockSize * 2)
        reset()
    }

    var silent: Bool {
        voices.limit == 0 && !modules[0].effects.hasTail && (!dual || !modules[1].effects.hasTail)
    }

    func bus(_ part: Int) -> Int { dual ? part / 16 : 0 }
    func mode(_ part: Int) -> Int { modules[bus(part)].profile }

    mutating func configure(_ profile: UInt32, _ device: UInt32,
                            _ rules: UnsafePointer<NeiroMappingRule>?, _ count: Int,
                            useGMForMissingVL: Bool = false, extendMelodicRange: Bool = false,
                            useBreathForVLPressure: Bool = false) throws {
        if profile > Profile.last { throw Failure(NEIRO_ERROR_PROFILE, "Unknown MIDI profile") }
        if device > 15 { throw Failure(NEIRO_ERROR_DEVICE, "Expected a device number from 0 to 15") }
        let next = Storage()
        try mapping.configure(rules, count, storage: next)
        mapping.useGMForMissingVL = useGMForMissingVL
        mapping.extendMelodicRange = extendMelodicRange
        mapping.useBreathForVLPressure = useBreathForVLPressure
        storage.takeUnretainedValue().configuration = next
        preferred = Int(profile)
        self.device = Int(device)
        reset()
    }

    mutating func advance(_ frames: Int) {
        var remaining = frames
        while remaining > 0 {
            let n = sensing.enabled ? linkSpan(remaining) : remaining
            advanceVoices(n)
            remaining -= n
        }
    }

    private mutating func advanceVoices(_ frames: Int) {
        if !skipping {
            modules[0].effects.clear()
            modules[1].effects.clear()
            voiceFilters.pointee.clear()
            skipping = true
        }
        modules[0].effects.insertion.advance(frames)
        for i in voices.indices where voices.slots[i].region != nil {
            if voices.slots[i].roll.active {
                _ = voices.slots[i].playRoll(nil, rate, frames, samples, scratch)
            } else {
                voices.slots[i].advance(frames, rate)
                voices.slots[i].expression?.pointee.skip()
            }
        }
        voices.trim()
    }

    // Even with no active voice or tail, the next note must meet the
    // same modulation phase after a silent gap on every mix destination.
    private mutating func skipSilence(_ frames: Int) {
        modules[0].effects.insertion.advance(frames)
        if modules[0].effects.xg.active { modules[0].effects.xg.skip(frames) }
        modules[0].effects.system.skip(frames)
    }

    // All destinations use the same voice, effects and timing path. Stride
    // is one for separate channels and two for interleaved samples.
    // A live host can stop at an existing block boundary. With no
    // interruption all callers synthesize exactly the same spans.
    @discardableResult
    mutating func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                         _ frames: Int, stride: Int, add: Bool, stop: RenderStop? = nil) -> Int {
        if frames <= 0 { return 0 }
        if !sensing.enabled { return synthesize(left, right, frames, stride: stride, add: add, stop: stop) }
        var offset = 0
        while offset < frames {
            let n = linkSpan(frames - offset)
            let used = synthesize(left + offset * stride, right + offset * stride, n,
                                  stride: stride, add: add, stop: stop)
            offset += used
            if used != n {
                // linkSpan advanced the entire interval. Keep timers at
                // the first unrendered frame before accepting input.
                sensing.move(used - n)
                break
            }
            if offset < frames && stop?.requested == true { break }
        }
        return offset
    }

    private mutating func synthesize(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                                     _ frames: Int, stride: Int, add: Bool, stop: RenderStop?) -> Int {
        skipping = false
        let assigned = modules[0].effects.insertion.mask
        let mono = modules[0].effects.insertion.mono
        let gsPitch = modules[0].effects.insertion.pitchMask
        let xgPitch = modules[0].effects.xg.pitchMask
        let sendPitch = modules[0].effects.xg.pitchSend
        let split = (gsPitch | xgPitch) != 0 || sendPitch
        if split && !(gsPitch != 0 ? modules[0].effects.insertion.hasTail : modules[0].effects.xg.hasTail) {
            modules[0].mix.firstChord = noteSerial
        }
        let xg = modules[0].effects.xg.mask, applyXG = modules[0].effects.xg.active
        let filterLayers = voiceFilters.pointee.enabled
        let eqParts = modules[0].effects.eq.parts
        let eqActive = modules[0].effects.eq.active
        #if arch(arm64)
        let mixed = bank.high != nil && bank.decodedBytes != 0
        let file = bank.high != nil && !mixed
        let direct = xg == 0 && assigned == 0 && eqParts == 0 && !filterLayers && !dual && !split
        #endif
        var offset = 0
        while offset < frames {
            let outL = left + offset * stride, outR = right + offset * stride
            if silent {
                skipSilence(frames - offset)
                if !add {
                    outL.update(repeating: 0, count: (frames - offset) * stride)
                    if stride == 1 { outR.update(repeating: 0, count: frames - offset) }
                }
                return frames
            }
            let count = min(Mix.blockSize, frames - offset)
            modules[0].mix.clear(equalize: eqActive && !modules[0].effects.eq.master)
            if dual { modules[1].mix.clear() }
            if split { modules[0].mix.attack.update(repeating: .zero, count: count) }
            if xg != 0 { modules[0].effects.xg.clearMix() }
            var order = voices.indices
            #if arch(arm64)
            var second = -1
            let windows = count >= 32 && PairWindows.isDense(order) ? pairWindows : nil
            windows?.pointee.beginBlock()
            #endif
            var next = order.nextSounding(in: voices.slots)
            while let i = next {
                next = order.nextSounding(in: voices.slots)
                let v = voices.slots.baseAddress! + i
                let channel = v.pointee.channel, b = bus(channel)
                #if arch(arm64)
                // Process consecutive sounding voices together, then send each to the
                // mixer in its original position and at its original age.
                let paired = i == second
                let age = paired ? v.pointee.age &- UInt64(count) : v.pointee.age
                let samples = paired ? self.samples + Mix.blockSize : self.samples
                var ready = paired
                // A MIDI event can leave even one frame to render. The steady
                // path checks both voices for the entire span. Keep a full
                // control period for moving filters and vibrato.
                if !paired, let j = next, !v.pointee.filter.bypass,
                   count >= 16 || v.pointee.steady {
                    let other = voices.slots.baseAddress! + j
                    // Imported presets already have decoded samples, even in a file bank.
                    let mapped = file || (mixed && v.pointee.region!.pointee.pcm == nil)
                    if v.pointee.steady {
                        ready = mapped
                            ? Voice.pairMapped(&v.pointee, &other.pointee, samples, samples + Mix.blockSize,
                                               count, bank, scratch)
                            : Voice.pair(&v.pointee, &other.pointee, samples, samples + Mix.blockSize, count, windows)
                    } else if v.pointee.filterEnvelopeOnly {
                        ready = mapped
                            ? Voice.pairMapped(&v.pointee, &other.pointee, samples, samples + Mix.blockSize,
                                               count, bank, scratch, movingAt: rate)
                            : Voice.movingPair(&v.pointee, &other.pointee, samples, samples + Mix.blockSize, count, rate, windows)
                    } else if !mapped && v.pointee.pitchVibrato != 0 {
                        ready = Voice.vibratoPair(&v.pointee, &other.pointee, samples, samples + Mix.blockSize,
                                                  count, rate)
                    }
                    if ready {
                        if direct, v.pointee.expression == nil, other.pointee.expression == nil,
                           modules[0].mix.addPair(v, other, samples, count) {
                            next = order.nextSounding(in: voices.slots)
                            continue
                        }
                        second = j
                    }
                }
                #else
                let age = v.pointee.age
                let ready = false
                #endif
                let active = ready ? count : (v.pointee.roll.active
                    ? v.pointee.playRoll(bank, rate, count, samples, scratch)
                    : v.pointee.render(bank, rate, samples, count, scratch: scratch))
                if let expression = v.pointee.expression {
                    expression.pointee.apply(samples, active, age, throat)
                }
                if filterLayers {
                    voiceFilters.pointee.apply(i, Int(v.pointee.eqIndex), age == 0, samples, active)
                }
                if xg != 0 && xg & (1 << channel) != 0 {
                    if xgPitch & (1 << channel) != 0 {
                        let level = (v.pointee.left + v.pointee.right) * 0.5
                        modules[0].mix.addAttack(v, samples, active, age: age, rate: rate, send: level)
                    }
                    modules[0].effects.xg.add(v, samples, active, bit: 1 << channel)
                    continue
                }
                let gs = assigned != 0 && assigned & (1 << channel) != 0 &&
                    (!dual || channels[channel].input < 16)
                if gs && gsPitch != 0 {
                    let level = (v.pointee.left + v.pointee.right) * 0.5 * v.pointee.dry
                    modules[b].mix.addAttack(v, samples, active, age: age, rate: rate, send: level)
                } else if sendPitch && v.pointee.delaySend != 0 {
                    modules[0].mix.addAttack(v, samples, active, age: age, rate: rate, send: v.pointee.delaySend)
                }
                if gs && mono {
                    let mix = modules[b].mix
                    let level = v.pointee.dry * 0.70710677
                    Mix.addPart(samples, active, mix.insertL, mix.insertR, level, level)
                    modules[b].mix.sends = 3
                    continue
                }
                let equalize = eqParts != 0 && eqParts & (1 << channel) != 0
                modules[b].mix.add(v, samples, active, gs: gs, equalize: equalize)
            }
            voices.trim()
            if applyXG { modules[0].effects.xg.process(&modules[0].mix, count, channels) }
            for b in 0..<(dual ? 2 : 1) {
                let mix = modules[b].mix
                let scale = gain * modules[b].master * modules[b].attenuation
                let l = scale * min(1, 1 - modules[b].pan)
                let r = scale * min(1, 1 + modules[b].pan)
                if mix.sends != 0 || modules[b].effects.hasTail || eqActive {
                    modules[b].effects.apply(mix, count)
                    if eqActive && modules[b].effects.eq.master {
                        modules[b].effects.eq.apply(mix, count)
                    }
                }
                else {
                    modules[b].effects.insertion.advance(count)
                    modules[b].effects.system.skip(count)
                }
                if add || b > 0 {
                    for i in 0..<count {
                        outL[stride * i] = outL[stride * i].plusProduct(mix.left[i], l)
                        outR[stride * i] = outR[stride * i].plusProduct(mix.right[i], r)
                    }
                } else {
                    // Start a new bus from positive zero just like the additive
                    // mixer. A zero master gain must not imprint the sign of
                    // the previous signal on PCM silence.
                    for i in 0..<count {
                        outL[stride * i] = Float.zero.plusProduct(mix.left[i], l)
                        outR[stride * i] = Float.zero.plusProduct(mix.right[i], r)
                    }
                }
                if mono && b == 0 {
                    for i in 0..<count {
                        outL[stride * i] = outL[stride * i].plusProduct(mix.insertL[i], scale)
                        outR[stride * i] = outR[stride * i].plusProduct(mix.insertR[i], scale)
                    }
                }
            }
            offset += count
            if offset < frames && stop?.requested == true { break }
        }
        return offset
    }

    mutating func mix(_ pcm: UnsafeMutablePointer<Int32>, _ frames: Int) {
        var offset = 0
        while offset < frames {
            if silent && !sensing.enabled {
                skipping = false
                skipSilence(frames - offset)
                return
            }
            let count = min(Mix.blockSize, frames - offset)
            render(integerMix, integerMix + 1, count, stride: 2, add: false)
            // Keep every bit of the existing Int32 mix until saturation.
            // NaN contributes silence, infinities saturate at the endpoints.
            for i in 0..<(2 * count) {
                let x = integerMix[i].isNaN ? 0 : Double(integerMix[i])
                let value = (x * 32_768).rounded() + Double(pcm[2 * offset + i])
                pcm[2 * offset + i] = Int32(value.clamped(Double(Int32.min), Double(Int32.max)))
            }
            offset += count
        }
    }
}
