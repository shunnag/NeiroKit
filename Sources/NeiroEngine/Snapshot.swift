// SPDX-License-Identifier: MIT

struct ModuleState {
    var profile = Profile.auto
    var master: Float = 1, attenuation: Float = 1, pan: Float = 0, tuning: Float = 0
    var transpose = 0
    var midiTuning: UInt8 = 128
    var mtReverb = SIMD4<UInt8>(0, 5, 3, 0)
    var fx = EffectSettings()
    var returns = GSReturnSettings()
    var variation = VariationSettings()
}

private extension DrumSetup {
    mutating func copy(from source: DrumSetup) {
        invalidateKeys()
        keys.update(from: source.keys, count: 128)
        receiveOff = source.receiveOff
        preset = source.preset
        tone = source.tone
    }
}

private extension MIDIStream {
    mutating func copy(from source: MIDIStream) {
        let destination = sysex
        self = MIDIStream(running: source.running, first: source.pending ? source.first : 0,
                          pending: source.pending, exclusive: source.exclusive, overflow: source.overflow,
                          length: source.overflow ? SnapshotCodec.streamPrefix : source.length, sysex: destination)
        // Never persist bytes from a completed or discarded message.
        let count = overflow ? 0 : length
        destination.update(from: source.sysex, count: count)
        (destination + count).update(repeating: 0, count: Self.capacity - count)
    }
}

// Stage all fields before changing the synth. No sample data, delay history
// or pointers are serialized. Resolve addresses against the destination bank.
private struct Snapshot {
    var dual = false
    var serial: UInt32 = 0
    var reserve = VoiceReserve()
    var mu = MUSettings()
    var vlSlots = VLSlots()
    var vlBoards = XGBoards()
    var sgBoards: XGBoards?
    var users: GSUserTones
    var userKits: GSUserKits
    var userEffects: GSUserEffects
    var insertion = GSInsertionSettings()
    var eq = EQSettings()
    var programs = XGPrograms()
    var system = XGSystemPrograms()
    let modules: UnsafeMutablePointer<ModuleState>
    let streams: UnsafeMutablePointer<MIDIStream>
    let channels: UnsafeMutablePointer<Channel>
    var drumIDs = SIMD32<UInt8>()
    let shared, local: Kit
    let filters: UnsafeMutablePointer<XGVoiceEQ>

    init(_ storage: Storage) throws {
        users = try GSUserTones(storage)
        userKits = try GSUserKits(storage)
        userEffects = try GSUserEffects(storage)
        modules = try storage.make(2) { ModuleState() }
        streams = try storage.streams()
        channels = try storage.make(32) { Channel() }
        shared = try storage.drums(4)
        local = try storage.drums(32)
        filters = try storage.buffer(repeating: XGVoiceEQ(), count: XGVoiceEQ.total).baseAddress!
    }

    // The legacy profile field ends at MT-32. Either GS group may
    // independently receive GM2 System On while dual mode is active.
    static func needsExtendedProfile(_ first: Int, _ second: Int, _ dual: Bool) -> Bool {
        first == Profile.gm2 || (dual ? second == Profile.gm2 : Profile.isLite(first))
    }

    static func usesBoard(_ channels: UnsafeMutablePointer<Channel>) -> Bool {
        // Both VL and SG are outside the version 1 range, even when
        // they need no extra control data in the snapshot.
        for i in 0..<32 where channels[i].selection.kind > Kind.sfxKit ||
                              channels[i].tone.request.kind > Kind.sfxKit {
            return true
        }
        return false
    }

    var returnsEdited: Bool {
        modules[0].returns != GSReturnSettings() || (dual && modules[1].returns != GSReturnSettings())
    }

    private var sections: UInt32 {
        SnapshotCodec.sections(eq, streams, programs, system, channels, shared, filters,
                               reserve, returnsEdited, modules[0].midiTuning, mu, vlSlots,
                               users.edited, userKits.edited, userEffects.edited, vlBoards.mask != 0, sgBoards != nil)
    }

    mutating func transfer(_ codec: inout SnapshotCodec) throws {
        try codec.flag(&dual)
        try codec.uint32(&serial)
        for i in 0..<2 { try codec.module(&modules[i]) }
        if codec.input != nil {
            reserve.reset(modules[0].profile, 0, dual ? 16 : 32)
            if dual { reserve.reset(modules[1].profile, 16, 32) }
        }
        for i in 0..<2 { try codec.stream(&streams[i]) }
        for i in 0..<32 {
            try codec.channel(&channels[i], &drumIDs[i], modules[dual ? i / 16 : 0].profile)
            if codec.input != nil { channels[i].vlTuning.scale = channels[i].scale }
        }
        for i in 0..<4 { try codec.kit(&shared[i]) }
        for i in 0..<32 { try codec.kit(&local[i]) }
        try codec.require(codec.position == SnapshotCodec.legacySize)
        if codec.extended {
            try codec.insertion(&insertion)
            let profile = modules[0].profile
            var mask = sections
            if codec.size > SnapshotCodec.extendedSize { try codec.uint32(&mask) }
            try codec.require(mask & ~SnapshotCodec.supported == 0 && codec.size == SnapshotCodec.bytes(mask))
            if mask & SnapshotCodec.equalizer != 0 {
                try codec.equalizer(&eq)
                try codec.require(!dual && eq.hasXG != eq.hasGS)
                try codec.require(eq.hasXG ? profile == Profile.xg : Profile.canUseGSEQ(profile))
            }
            if mask & SnapshotCodec.longSysEx != 0 {
                for i in 0..<2 { try codec.streamTail(&streams[i]) }
            }
            if mask & SnapshotCodec.xgEffects != 0 {
                try codec.require(!dual && profile == Profile.xg)
                try codec.xgPrograms(&programs, modules[0].variation.type)
            }
            if mask & SnapshotCodec.controls != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<32 { try codec.xgControls(&channels[i].xgControls) }
            }
            if mask & SnapshotCodec.systemEffects != 0 {
                try codec.require(!dual && profile == Profile.xg)
                try codec.systemEffect(&system.reverb, room: true)
                try codec.systemEffect(&system.chorus, room: false)
            }
            if mask & SnapshotCodec.xgDrumOff != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<4 { try codec.xgDrumOff(&shared[i]) }
            }
            if mask & SnapshotCodec.gsControls != 0 {
                for i in 0..<32 {
                    try codec.gsControls(&channels[i].gsControls, modules[dual ? i / 16 : 0].profile)
                }
            }
            if mask & SnapshotCodec.xgPitch != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<32 {
                    try codec.xgPitch(&channels[i].xgPitch)
                    if codec.input != nil { channels[i].vlTuning.pitch = channels[i].xgPitch }
                }
            }
            if mask & SnapshotCodec.partEQ != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<32 { try codec.voiceEQ(&filters[i]) }
            }
            if mask & SnapshotCodec.drumEQ != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for setup in 0..<4 {
                    for key in 13...91 { try codec.voiceEQ(&filters[XGVoiceEQ.drum(setup, key)]) }
                }
            }
            if mask & SnapshotCodec.vl != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<32 { try codec.vl(&channels[i].vl) }
            }
            if mask & SnapshotCodec.drumVelocity != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for setup in 0..<4 { try codec.drumVelocity(&shared[setup]) }
            }
            if mask & SnapshotCodec.reserve != 0 {
                try codec.reserve(&reserve, modules[0].profile, modules[1].profile, dual)
            }
            if mask & SnapshotCodec.gsReturns != 0 {
                for i in 0..<2 {
                    try codec.gsReturns(&modules[i].returns, modules[i].profile, dual, i == 0 || dual)
                }
            }
            if mask & SnapshotCodec.midiTuning != 0 {
                try codec.require(!dual && profile == Profile.xg)
                try codec.referenceTuning(&modules[0].midiTuning)
            }
            if mask & SnapshotCodec.vlControls != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<16 { try codec.articulation(&channels[i]) }
            }
            if mask & SnapshotCodec.muSystem != 0 {
                try codec.require(!dual && (profile == Profile.xg || profile == Profile.gm))
                try codec.muSettings(&mu)
                try codec.require(profile != Profile.gm || mu.receiveSystemOn)
            }
            if mask & SnapshotCodec.vlSources != 0 {
                try codec.require(!dual && (profile == Profile.xg || profile == Profile.gm))
                try codec.vlSources(&vlSlots)
            }
            if mask & SnapshotCodec.vlNative != 0 {
                try codec.require(!dual && profile == Profile.xg)
                var system = channels[0].vlControls.system
                try codec.vlNative(&system)
                for i in 0..<16 { channels[i].vlControls.system = system }
            }
            if mask & SnapshotCodec.gsUsers != 0 {
                try codec.gsUsers(&users)
            }
            if mask & SnapshotCodec.gsUserKits != 0 {
                try codec.gsUserKits(&userKits)
            }
            if mask & SnapshotCodec.gsUserEffects != 0 {
                try codec.gsUserEffects(&userEffects)
            }
            if mask & SnapshotCodec.vlAssignments != 0 {
                try codec.require(!dual && profile == Profile.xg)
                try codec.assignments(&vlBoards)
            }
            if mask & SnapshotCodec.vlIntonation != 0 {
                try codec.require(!dual && profile == Profile.xg)
                for i in 0..<16 { try codec.vlTuning(&channels[i].vlTuning) }
            }
            if mask & SnapshotCodec.vlScaling != 0 {
                try codec.require(!dual && profile == Profile.xg)
                var scale = channels[0].vlControls.keyScaling
                try codec.vlScaling(&scale)
                for i in 0..<16 { channels[i].vlControls.keyScaling = scale }
            }
            if mask & SnapshotCodec.sgAssignments != 0 {
                try codec.require(!dual && profile == Profile.xg)
                var boards = sgBoards ?? XGBoards()
                try codec.assignments(&boards)
                sgBoards = boards
            }
            try codec.require(mask == sections)
            if insertion != GSInsertionSettings() {
                try codec.require(profile == Profile.auto || profile == Profile.pro)
                try codec.require(!dual || insertion.parts >> 16 == 0)
            } else {
                try codec.require(mask != 0 || Snapshot.needsExtendedProfile(profile, modules[1].profile, dual) ||
                    (!dual && profile == Profile.xg && Snapshot.usesBoard(channels)))
            }
            if profile != Profile.xg { try codec.require(modules[0].variation == VariationSettings()) }
        } else {
            try codec.require(sections == 0)
        }
        try codec.require(codec.position == codec.size)
        if codec.input != nil && !dual && modules[0].profile == Profile.xg && system == XGSystemPrograms() {
            system.upgrade(&modules[0].fx)
        }
    }

    mutating func capture(_ s: Synth) throws {
        dual = s.dual
        insertion = s.modules[0].effects.insertion.settings
        eq = s.modules[0].effects.eq.settings
        programs = s.modules[0].effects.xg.programs
        system = s.modules[0].effects.system.programs
        serial = UInt32(truncatingIfNeeded: s.noteSerial)
        reserve = s.voices.reserve
        mu = s.mu
        vlSlots = s.mapping.vlSlots
        vlBoards = s.vlBoards
        sgBoards = s.sgBoards
        users.copy(from: s.mapping.users)
        userKits.copy(from: s.mapping.userKits)
        userEffects.copy(from: s.userEffects)
        for i in 0..<(dual ? 2 : 1) {
            let m = s.modules[i]
            modules[i] = ModuleState(profile: m.profile, master: m.master, attenuation: m.attenuation,
                                     pan: m.pan, tuning: m.tuning, transpose: m.transpose,
                                     midiTuning: m.midiTuning, mtReverb: m.effects.mtReverb, fx: m.effects.settings,
                                     returns: m.effects.returns.settings, variation: m.effects.xg.variation)
        }
        for i in 0..<2 { streams[i].copy(from: s.streams[i]) }
        channels.update(from: s.channels, count: 32)
        filters.update(from: s.voiceFilters.pointee.settings, count: XGVoiceEQ.total)
        for i in 0..<32 {
            guard let kit = channels[i].drum else { continue }
            if kit == s.localDrums + i { drumIDs[i] = 1 }
            for j in 0..<4 where kit == s.sharedDrums + j { drumIDs[i] = UInt8(j + 2) }
            guard drumIDs[i] != 0 else { throw SnapshotError.invalid }
        }
        for i in 0..<4 { shared[i].copy(from: s.sharedDrums[i]) }
        for i in 0..<32 { local[i].copy(from: s.localDrums[i]) }
    }

    private func resolve(_ s: Synth, _ address: inout ToneAddress) -> Choice {
        address.percussion = .native
        switch address.source {
        case .direct:
            guard let p = s.bank.find(address.bank, address.program) else { return .silent(Reason.missing) }
            return Choice(p, Resolution.direct)
        case .midi:
            let choice = s.mapping.resolve(address.request, address.previousLSB, mu.map)
            if choice.resolution == Resolution.retained { return .silent(choice.reason) }
            address.percussion = choice.percussion
            return choice
        case .none: return .silent(0)
        }
    }

    func bind(_ original: Synth) {
        // Resolve against the donor's source pointers and the host's
        // local bank, mapping rules and substitution policy.
        var s = original
        s.mapping.vlSlots = vlSlots
        s.mapping.users = users
        s.mapping.userKits = userKits
        for i in 0..<4 { shared[i].preset = resolve(s, &shared[i].tone).preset }
        for i in 0..<32 { local[i].preset = resolve(s, &local[i].tone).preset }
        for i in 0..<32 {
            let m = modules[dual ? i / 16 : 0]
            let ch = channels + i
            ch.pointee.masterCents = m.tuning.plusProduct(Float(m.transpose), 100)
            ch.pointee.lastKit = resolve(s, &ch.pointee.kitTone).preset
            let choice = resolve(s, &ch.pointee.tone)
            ch.pointee.preset = choice.preset
            ch.pointee.user = choice.user
            // Keep ignored requests visible after restoring the sounding tone.
            if ch.pointee.selection.resolution == Resolution.retained || ch.pointee.tone.source == .none { continue }
            if ch.pointee.tone.source == .midi {
                let r = ch.pointee.tone.request
                if Profile.isXG(r.map) && r.kind == Kind.melodic && choice.preset != nil {
                    ch.pointee.lastLSB = choice.variation
                }
                if r.kind == Kind.drum && r.program != ch.pointee.selection.program {
                    ch.pointee.selection.resolution = choice.preset != nil ? Resolution.fallback : Resolution.silent
                    continue
                }
            }
            ch.pointee.selection.resolution = choice.resolution
            ch.pointee.selection.reason = choice.reason
        }
    }

    func commit(_ s: inout Synth) {
        for i in s.voices.indices { s.voices.slots[i].region = nil }
        s.voices.trim()
        for i in 0..<32 { s.voices.vlKeys[i].clear() }
        s.dual = dual
        s.skipping = false
        s.sensing = ActiveSensing()
        s.noteSerial = UInt64(serial)
        s.voices.reserve = reserve
        s.mu = mu
        s.vlBoards = vlBoards
        s.sgBoards = sgBoards
        s.mapping.vlSlots = vlSlots
        s.mapping.users.copy(from: users)
        s.mapping.userKits.copy(from: userKits)
        s.userEffects.copy(from: userEffects)
        for i in 0..<2 {
            let m = modules[i]
            s.modules[i].profile = m.profile
            s.modules[i].master = m.master
            s.modules[i].attenuation = m.attenuation
            s.modules[i].pan = m.pan
            s.modules[i].tuning = m.tuning
            s.modules[i].midiTuning = m.midiTuning
            s.modules[i].transpose = m.transpose
            s.modules[i].effects.clear()
            s.modules[i].effects.mtReverb = m.mtReverb
            s.modules[i].effects.settings = m.fx
            s.modules[i].effects.returns.configure(m.returns)
            s.modules[i].effects.xg.restore(i == 0 ? programs : XGPrograms(), m.variation)
            s.modules[i].effects.system.restore(system, enabled: i == 0 && !dual && m.profile == Profile.xg)
            s.modules[i].effects.insertion.restore(i == 0 ? insertion : GSInsertionSettings())
            s.modules[i].effects.eq.restore(i == 0 ? eq : EQSettings())
            s.streams[i].copy(from: streams[i])
        }
        for i in 0..<4 { s.sharedDrums[i].copy(from: shared[i]) }
        for i in 0..<32 { s.localDrums[i].copy(from: local[i]) }
        s.channels.update(from: channels, count: 32)
        for i in 0..<XGVoiceEQ.total { s.voiceFilters.pointee.replace(i, filters[i]) }
        s.voiceFilters.pointee.clear()
        s.rebuildReceivers()
        for i in 0..<32 {
            let id = Int(drumIDs[i])
            s.channels[i].drum = id == 0 ? nil : id == 1 ? s.localDrums + i : s.sharedDrums + (id - 2)
        }
    }
}

@_cdecl("neiro_synth_snapshot_size")
public func snapshotSize(_ handle: OpaquePointer?) -> Int {
    guard let handle else { return 0 }
    let module = Instrument(handle).pointee.modules
    let mask = SnapshotCodec.sections(module[0].effects.eq.settings, Instrument(handle).pointee.streams,
                                      module[0].effects.xg.programs, module[0].effects.system.programs,
                                      Instrument(handle).pointee.channels, Instrument(handle).pointee.sharedDrums,
                                      Instrument(handle).pointee.voiceFilters.pointee.settings,
                                      Instrument(handle).pointee.voices.reserve,
                                      module[0].effects.returns.settings != GSReturnSettings() ||
                                        (Instrument(handle).pointee.dual && module[1].effects.returns.settings != GSReturnSettings()),
                                      module[0].midiTuning, Instrument(handle).pointee.mu,
                                      Instrument(handle).pointee.mapping.vlSlots,
                                      Instrument(handle).pointee.mapping.users.edited,
                                      Instrument(handle).pointee.mapping.userKits.edited,
                                      Instrument(handle).pointee.userEffects.edited,
                                      Instrument(handle).pointee.vlBoards.mask != 0,
                                      Instrument(handle).pointee.sgBoards != nil)
    if mask != 0 { return SnapshotCodec.bytes(mask) }
    if Snapshot.needsExtendedProfile(module[0].profile, module[1].profile, Instrument(handle).pointee.dual) ||
        (module[0].profile == Profile.xg && Snapshot.usesBoard(Instrument(handle).pointee.channels)) {
        return SnapshotCodec.extendedSize
    }
    return module[0].effects.insertion.settings == GSInsertionSettings()
        ? SnapshotCodec.legacySize : SnapshotCodec.extendedSize
}

@_cdecl("neiro_synth_snapshot")
public func saveState(_ handle: OpaquePointer?, _ buffer: UnsafeMutableRawPointer?, _ capacity: Int) -> Int {
    let size = snapshotSize(handle)
    guard let handle, let buffer, UInt(bitPattern: capacity) >= size else { return 0 }
    let storage = Storage()
    defer { withExtendedLifetime(storage) {} }
    do {
        var image = try Snapshot(storage)
        try image.capture(Instrument(handle).pointee)
        var writer = SnapshotCodec(writing: buffer, size: size)
        var crc: UInt32 = 0
        try writer.header(&crc)
        try image.transfer(&writer)
        crc = SnapshotCodec.checksum(buffer, size: size)
        writer = SnapshotCodec(writing: buffer, size: size)
        try writer.header(&crc)
        return size
    } catch { return 0 }
}

@_cdecl("neiro_synth_restore")
public func restoreState(_ handle: OpaquePointer?, _ buffer: UnsafeRawPointer?, _ size: Int) -> Int32 {
    guard let handle, let buffer, SnapshotCodec.validSize(size) else {
        return 0
    }
    let storage = Storage()
    defer { withExtendedLifetime(storage) {} }
    do {
        var reader = SnapshotCodec(reading: buffer, size: size)
        var crc: UInt32 = 0
        try reader.header(&crc)
        guard crc == SnapshotCodec.checksum(buffer, size: size) else { return 0 }
        var image = try Snapshot(storage)
        try image.transfer(&reader)
        let synth = Instrument(handle)
        image.bind(synth.pointee)
        image.commit(&synth.pointee)
        return 1
    } catch { return 0 }
}
