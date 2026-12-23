// SPDX-License-Identifier: MIT
import NeiroCore

// NKSY. These counts are on disk, independent of Swift's layout.
// Keep the field order shared between save and restore.
enum SnapshotError: Error { case invalid }

struct SnapshotCodec {
    static let streamPrefix = 1024
    static let headerSize = 16, moduleSize = 156, streamSize = 7 + streamPrefix, channelSize = 344
    static let drumSize = 11 + 128 * 16
    static let legacySize = headerSize + 5 + 2 * (moduleSize + streamSize) + 32 * channelSize + 36 * drumSize
    static let extendedSize = legacySize + 4 + 2 + 32
    let size: Int
    var extended: Bool { size >= Self.extendedSize }

    // Version 2 retains its original prefix. A nonempty optional block has
    // a presence mask followed by its fields in bit order. Refuse unknown
    // bits, unsupported combinations and inconsistent lengths on restore.
    static let equalizer: UInt32 = 1
    static let longSysEx: UInt32 = 2
    static let xgEffects: UInt32 = 4
    static let controls: UInt32 = 8
    static let systemEffects: UInt32 = 16
    static let xgDrumOff: UInt32 = 32
    static let gsControls: UInt32 = 64
    static let xgPitch: UInt32 = 128
    static let partEQ: UInt32 = 256
    static let drumEQ: UInt32 = 512
    static let vl: UInt32 = 1024
    static let drumVelocity: UInt32 = 2048
    static let reserve: UInt32 = 4096
    static let gsReturns: UInt32 = 8192
    static let midiTuning: UInt32 = 16384
    static let vlControls: UInt32 = 32768
    static let muSystem: UInt32 = 65536
    static let vlSources: UInt32 = 131072
    static let vlNative: UInt32 = 262144
    static let gsUsers: UInt32 = 524288
    static let gsUserKits: UInt32 = 1048576
    static let gsUserEffects: UInt32 = 2097152
    static let vlAssignments: UInt32 = 4194304
    static let vlIntonation: UInt32 = 8388608
    static let vlScaling: UInt32 = 16777216
    static let sgAssignments: UInt32 = 33554432
    static let supported = equalizer | longSysEx | xgEffects | controls | systemEffects | xgDrumOff |
        gsControls | xgPitch | partEQ | drumEQ | vl | drumVelocity | reserve | gsReturns | midiTuning |
        vlControls | muSystem | vlSources | vlNative | gsUsers | gsUserKits | gsUserEffects | vlAssignments | vlIntonation |
        vlScaling | sgAssignments

    static func sections(_ eq: EQSettings, _ streams: UnsafeMutablePointer<MIDIStream>, _ programs: XGPrograms,
                         _ system: XGSystemPrograms, _ channels: UnsafeMutablePointer<Channel>, _ kits: Kit,
                         _ filters: UnsafePointer<XGVoiceEQ>, _ reservation: borrowing VoiceReserve,
                         _ returnsEdited: Bool, _ reference: UInt8, _ mu: MUSettings,
                         _ slots: borrowing VLSlots, _ usersEdited: Bool, _ kitsEdited: Bool,
                         _ effectsEdited: Bool, _ assigned: Bool, _ sgAssigned: Bool) -> UInt32 {
        var mask: UInt32 = eq == EQSettings() ? 0 : equalizer
        for i in 0..<2 where streams[i].length > streamPrefix && !streams[i].overflow { mask |= longSysEx }
        if programs != XGPrograms() { mask |= xgEffects }
        if reservation.edited { mask |= reserve }
        if returnsEdited { mask |= gsReturns }
        if reference != 128 { mask |= midiTuning }
        if mu != MUSettings() { mask |= muSystem }
        if usersEdited { mask |= gsUsers }
        if kitsEdited { mask |= gsUserKits }
        if effectsEdited { mask |= gsUserEffects }
        if assigned { mask |= vlAssignments }
        if sgAssigned { mask |= sgAssignments }
        for i in 0..<16 where channels[i].xgPart {
            if channels[i].vlTuning.scale != channels[i].scale || channels[i].vlTuning.pitch != channels[i].xgPitch {
                mask |= vlIntonation
                break
            }
        }
        if slots != VLSlots() { mask |= vlSources }
        if channels[0].vlControls.system != VLSystem() { mask |= vlNative }
        if channels[0].vlControls.keyScaling != VLKeyScaling() { mask |= vlScaling }
        for i in 0..<16 where channels[i].vlControls.changed || channels[i].vlControls.zeroes != 0 {
            mask |= vlControls
            break
        }
        if system != XGSystemPrograms() { mask |= systemEffects }
        for i in 0..<4 where kits[i].receiveOff != 0 { mask |= xgDrumOff; break }
        for i in 0..<32 where channels[i].xgControls.changed { mask |= controls; break }
        for i in 0..<32 where channels[i].gsControls.changed { mask |= gsControls; break }
        for i in 0..<32 where channels[i].xgPitch != XGPitchEG() { mask |= xgPitch; break }
        for i in 0..<32 where filters[i] != XGVoiceEQ() { mask |= partEQ; break }
        for i in 0..<32 where channels[i].vl != VLEdits() { mask |= vl; break }
        velocity: for i in 0..<4 {
            for key in 13...91 {
                let settings = kits[i].keys[key]
                if settings.velocityPitch != 0 || settings.velocityCutoff != 0 {
                    mask |= drumVelocity
                    break velocity
                }
            }
        }
        drum: for i in 0..<4 {
            for key in 13...91 where filters[XGVoiceEQ.drum(i, key)] != XGVoiceEQ() {
                mask |= drumEQ
                break drum
            }
        }
        return mask
    }

    static func bytes(_ mask: UInt32) -> Int {
        if mask == 0 { return extendedSize }
        var n = extendedSize + 4
        if mask & equalizer != 0 { n += 4 + 4 + 21 }
        if mask & longSysEx != 0 { n += 2 * (MIDIStream.capacity - streamPrefix) }
        if mask & xgEffects != 0 { n += 3 * (3 + 5 + 16 * 2) }
        if mask & controls != 0 { n += 32 * (XGControls.size - 1) }
        if mask & systemEffects != 0 { n += 2 * (2 + 16) }
        if mask & xgDrumOff != 0 { n += 4 * 16 }
        if mask & gsControls != 0 { n += 32 * GSControls.size }
        if mask & xgPitch != 0 { n += 32 * 4 }
        if mask & partEQ != 0 { n += XGVoiceEQ.parts * XGVoiceEQ.fields }
        if mask & drumEQ != 0 { n += 4 * 79 * XGVoiceEQ.fields }
        if mask & vl != 0 { n += 32 * 2 }
        if mask & drumVelocity != 0 { n += 4 * 79 * 2 }
        if mask & reserve != 0 { n += 32 }
        if mask & gsReturns != 0 { n += 2 * GSReturnSettings.size }
        if mask & midiTuning != 0 { n += 1 }
        if mask & vlControls != 0 { n += 16 * (2 * VLControls.count + 1) }
        if mask & muSystem != 0 { n += 4 }
        if mask & vlSources != 0 { n += 128 }
        if mask & vlNative != 0 { n += VLSystem.count }
        if mask & gsUsers != 0 { n += 256 * 11 }
        if mask & gsUserKits != 0 { n += 24 + 256 * 12 }
        if mask & gsUserEffects != 0 { n += 64 * 22 }
        if mask & vlAssignments != 0 { n += XGBoards.count }
        if mask & vlIntonation != 0 { n += 16 * 16 }
        if mask & vlScaling != 0 { n += 4 }
        if mask & sgAssignments != 0 { n += XGBoards.count }
        return n
    }

    static func validSize(_ n: Int) -> Bool {
        n == legacySize || (extendedSize...bytes(supported)).contains(n)
    }

    let input: UnsafeRawPointer?
    let output: UnsafeMutableRawPointer?
    private(set) var position = 0

    init(reading input: UnsafeRawPointer, size: Int) {
        self.size = size
        self.input = input
        self.output = nil
    }

    init(writing output: UnsafeMutableRawPointer, size: Int) {
        self.size = size
        self.input = nil
        self.output = output
    }

    // CRC-32/ISO-HDLC of the payload.
    private static let table: [UInt32] = (0..<256).map { i in
        var x = UInt32(i)
        for _ in 0..<8 { x = (x >> 1) ^ (x & 1 == 0 ? 0 : 0xedb8_8320) }
        return x
    }

    static func checksum(_ address: UnsafeRawPointer, size: Int) -> UInt32 {
        var x = UInt32.max
        let bytes = UnsafeRawBufferPointer(start: address, count: size)
        for i in headerSize..<size {
            x = (x >> 8) ^ table[Int((x ^ UInt32(bytes[i])) & 255)]
        }
        return ~x
    }

    func require(_ valid: Bool) throws {
        if !valid { throw SnapshotError.invalid }
    }

    private mutating func bits<T: FixedWidthInteger & BitwiseCopyable>(_ value: inout T) throws {
        let width = MemoryLayout<T>.size
        try require(position + width <= size)
        if let input {
            value = T(littleEndian: input.loadUnaligned(fromByteOffset: position, as: T.self))
        } else {
            output!.storeBytes(of: value.littleEndian, toByteOffset: position, as: T.self)
        }
        position += width
    }

    private mutating func byte<T: FixedWidthInteger>(_ value: inout T, _ low: Int = 0, _ high: Int = 127) throws {
        var raw = UInt8(truncatingIfNeeded: value)
        try bits(&raw)
        let n = low < 0 ? Int(Int8(bitPattern: raw)) : Int(raw)
        try require(n >= low && n <= high)
        if input != nil { value = T(n) }
        else { try require(n == Int(value)) }
    }

    mutating func flag(_ value: inout Bool) throws {
        var raw: UInt8 = value ? 1 : 0
        try byte(&raw, 0, 1)
        value = raw != 0
    }

    private mutating func word<T: FixedWidthInteger>(_ value: inout T, _ max: Int = 65_535) throws {
        var raw = UInt16(truncatingIfNeeded: value)
        try bits(&raw)
        try require(raw <= max)
        if input == nil { try require(Int(raw) == Int(value)) }
        value = T(raw)
    }

    mutating func uint32(_ value: inout UInt32) throws { try bits(&value) }

    private mutating func number(_ value: inout Float, _ low: Float = 0, _ high: Float = 1) throws {
        var raw = value.bitPattern
        try bits(&raw)
        value = Float(bitPattern: raw)
        try require(value >= low && value <= high)
    }

    mutating func header(_ crc: inout UInt32) throws {
        let expected: UInt32 = extended ? 2 : 1
        var version = expected, magic: UInt32 = 0x5953_4b4e, length = UInt32(size)
        try bits(&version)
        try bits(&magic)
        try bits(&length)
        try bits(&crc)
        try require(version == expected && magic == 0x5953_4b4e && length == size)
    }

    mutating func insertion(_ settings: inout GSInsertionSettings) throws {
        try uint32(&settings.parts)
        try word(&settings.program)
        let spec = GSProgram(settings.program)
        try require(spec.supported)
        for i in 0..<32 { try byte(&settings.parameters[i]) }
        for slot in 0..<2 where settings.parameters[0x1b + 2 * slot] == 0 {
            try require(settings.parameters[slot] == 0)
        }
        for i in 2..<32 {
            let value = Int(settings.parameters[i])
            try require(spec.acceptsStored(i, value))
        }
    }

    mutating func equalizer(_ eq: inout EQSettings) throws {
        try uint32(&eq.parts)
        for i in 0..<4 {
            try byte(&eq.gs[i])
            try require(EQSettings.validGS(i, Int(eq.gs[i])))
        }
        for i in 0...20 {
            try byte(&eq.xg[i])
            if i == 8 || i == 12 || i == 16 { try require(eq.xg[i] == 0) }
            else { try require(EQSettings.validXG(i, Int(eq.xg[i]))) }
        }
    }

    mutating func module(_ m: inout ModuleState) throws {
        let start = position
        try byte(&m.profile, 0, extended ? Profile.last : Profile.mt32)
        try number(&m.master)
        try number(&m.attenuation)
        try number(&m.pan, -1, 1)
        try number(&m.tuning, -103, 103)
        try byte(&m.transpose, -24, 24)
        try byte(&m.mtReverb[0], 0, 3)
        try byte(&m.mtReverb[1], 0, 7)
        try byte(&m.mtReverb[2], 0, 7)
        try require(m.profile == Profile.mt32 || m.mtReverb[0] == 0)
        try effects(&m.fx)
        try variation(&m.variation)
        try require(position - start == Self.moduleSize)
    }

    private mutating func effects(_ s: inout EffectSettings) throws {
        try number(&s.roomLevel, 0, 2)
        try number(&s.chorusLevel, 0, 2)
        try number(&s.feedback, 0, 1.25)
        try number(&s.chorusToRoom, 0, 2)
        try number(&s.chorusToDelay)
        try number(&s.delayToRoom)
        try number(&s.chorusRate, 0, 26)
        try number(&s.chorusDepth, 0, 0.02)
        try number(&s.chorusDelay, 0, 0.026)
        try number(&s.chorusFeedback, -0.9, 0.9)
        try number(&s.delayLevel, 0, 2)
        try number(&s.delayTime)
        try number(&s.delayFeedback, -0.95, 0.95)
        try number(&s.leftRatio, 0, 5)
        try number(&s.rightRatio, 0, 5)
        try number(&s.centerLevel)
        try number(&s.leftLevel)
        try number(&s.rightLevel)
        try number(&s.returnPan, -1, 1)
        try number(&s.chorusPan, -1, 1)
        try flag(&s.delayEnabled)
        try byte(&s.reverbType)
        try byte(&s.chorusType)
    }

    private mutating func variation(_ v: inout VariationSettings) throws {
        try byte(&v.type)
        try byte(&v.part)
        try byte(&v.inputs, 0, 2)
        try flag(&v.system)
        try require(XGProgram.validPart(v.part))
        try number(&v.level, 0, 2)
        try number(&v.pan, -1, 1)
        try number(&v.toRoom, 0, 2)
        try number(&v.toChorus, 0, 2)
        try number(&v.dry)
        try number(&v.wet)
        try number(&v.damping)
        try number(&v.extra)
        for i in 0..<4 {
            try word(&v.times[i], v.type >= 7 ? 7430 : 14860)
            try require(v.times[i] > 0)
        }
        try number(&v.feedback.x, -0.95, 0.95)
        try number(&v.feedback.y, -0.95, 0.95)
    }

    mutating func systemEffect(_ p: inout XGProgram, room: Bool) throws {
        try byte(&p.msb)
        try byte(&p.lsb)
        for i in 0..<16 { try byte(&p.values[i]) }
        try require(XGSystemPrograms.supports(p, room: room) && p.valid)
    }

    mutating func vl(_ edits: inout VLEdits) throws {
        try byte(&edits.lower)
        try require(edits.lower == 0 || (40...88).contains(edits.lower))
        try byte(&edits.depth)
    }

    mutating func voiceEQ(_ eq: inout XGVoiceEQ) throws {
        try byte(&eq.low)
        try byte(&eq.high)
        try byte(&eq.bass, 4, 40)
        try byte(&eq.treble, 28, 58)
        try byte(&eq.hpf)
    }

    mutating func vlScaling(_ value: inout VLKeyScaling) throws {
        for i in 0..<4 { try byte(&value.settings[i]) }
    }

    mutating func vlTuning(_ value: inout VLIntonation) throws {
        for i in 0..<12 { try byte(&value.scale[i], -64, 63) }
        try xgPitch(&value.pitch)
    }

    mutating func xgPitch(_ pitch: inout XGPitchEG) throws {
        for i in 0..<4 { try byte(&pitch.data[i]) }
    }

    mutating func gsControls(_ paths: inout GSControls, _ profile: Int) throws {
        var first = paths.firstCC, second = paths.secondCC
        try byte(&first, 0, 95)
        try byte(&second, 0, 95)
        if input != nil {
            paths.assign(true, first)
            paths.assign(false, second)
        }
        for index in 0..<66 where index != GSControls.bendRange {
            var value = paths[index]
            try byte(&value)
            try require(GSControls.valid(index, value))
            if input != nil { paths[index] = value }
        }
        if input != nil { paths.refresh() }
        try require(!paths.changed || profile == Profile.auto || Profile.isGS(profile))
    }

    mutating func xgControls(_ paths: inout XGControls) throws {
        for i in 0..<XGControls.size where i != 6 {
            var value = Int(paths.data[i])
            try byte(&value)
            try require(XGControls.valid(i, value))
            if input != nil { paths.set(i, value) }
        }
    }

    private mutating func xgProgram(_ p: inout XGProgram) throws {
        try byte(&p.msb)
        try byte(&p.lsb)
        try byte(&p.part)
        for i in 0..<5 { try byte(&p.controls[i]) }
        for i in 0..<16 { try word(&p.values[i], 16383) }
        try require(p.valid)
    }

    mutating func xgPrograms(_ image: inout XGPrograms, _ type: Int) throws {
        try xgProgram(&image.first)
        try xgProgram(&image.second)
        try xgProgram(&image.variation)
        try require(!image.first.room || image.first[12] <= 2)
        try require(!image.second.room || image.second[12] <= 2)
        // The original module record carries the Variation connection and
        // delay taps. Never accept a second conflicting copy of those fields.
        let p = image.variation
        try require(p.part == 127 && (p.active || (p.msb == 0 && p.lsb == 0)))
        if p.active { try require((p.lsb == 0 ? p.msb : 0) == type) }
        if p.delay {
            var initial = XGProgram()
            initial.select(p.msb, 0)
            for id in 1...10 { try require(p[id] == initial[id]) }
        }
    }

    mutating func stream(_ s: inout MIDIStream) throws {
        let start = position
        try byte(&s.running, 0, 0xef)
        try byte(&s.first)
        try flag(&s.pending)
        try flag(&s.exclusive)
        try flag(&s.overflow)
        try word(&s.length, MIDIStream.capacity)
        try require(s.running == 0 || (s.running >= 0x80 && !s.exclusive))
        try require(!s.pending || (s.running != 0 && s.running & 0xe0 != 0xc0))
        try require(s.pending || s.first == 0)
        try require(s.length == 0 || s.exclusive)
        // Discarded messages use the original overflow marker. Restoring
        // an older snapshot must keep discarding until the next status.
        try require(!s.overflow || s.length == Self.streamPrefix)
        for i in 0..<Self.streamPrefix { try byte(&s.sysex[i], 0, i < s.length ? 127 : 0) }
        try require(position - start == Self.streamSize)
    }

    mutating func streamTail(_ s: inout MIDIStream) throws {
        for i in Self.streamPrefix..<MIDIStream.capacity {
            try byte(&s.sysex[i], 0, i < s.length ? 127 : 0)
        }
    }

    private mutating func tone(_ address: inout ToneAddress, profile: Int? = nil) throws {
        var source = address.source.rawValue
        try byte(&source, 0, 2)
        address.source = ToneAddress.Source(rawValue: source)!
        var r = address.request
        try byte(&r.map, 0, extended ? Profile.last : Profile.mt32)
        try byte(&r.kind, 0, extended ? Kind.sg : Kind.sfxKit)
        try byte(&r.msb)
        try byte(&r.lsb)
        try byte(&r.program)
        try byte(&address.previousLSB)
        try word(&address.bank)
        try word(&address.program)
        try require(address.source == .direct || (address.bank == 0 && address.program == 0))
        try require(r.kind < Kind.sfx || Profile.isXG(r.map))
        try require(r.kind != Kind.vl || Kind.vlAddress(r.msb, r.lsb))
        if r.kind == Kind.sg {
            try require(profile == Profile.xg && Kind.sgAddress(r.map, r.msb, r.lsb))
        }
        if address.source != .midi {
            try require(r.map == 0 && r.kind == 0 && r.msb == 0 && r.lsb == 0 &&
                        r.program == 0 && address.previousLSB == 0)
        }
        address.request = r
    }

    // Drum ID 0 means melodic, 1 a private kit, 2..5 shared setups.
    mutating func channel(_ ch: inout Channel, _ drum: inout UInt8, _ profile: Int) throws {
        let start = position
        ch.xgPart = profile == Profile.xg
        ch.gsPart = Profile.isGS(profile)
        for i in 0..<128 { try byte(&ch.cc[i]) }
        for i in 0..<128 { try byte(&ch.pressure[i]) }
        try uint32(&ch.receive.mask)
        try require(ch.receive.mask >> Receive.count.rawValue == 0)
        try byte(&ch.input)
        try byte(&ch.aftertouch)
        try byte(&ch.selection.map, 0, extended ? Profile.last : Profile.mt32)
        try byte(&ch.selection.kind, 0, extended ? Kind.sg : Kind.sfxKit)
        try byte(&ch.selection.msb)
        try byte(&ch.selection.lsb)
        if ch.selection.kind == Kind.vl {
            try require(Profile.isXG(profile) && Kind.vlAddress(Int(ch.selection.msb), Int(ch.selection.lsb)))
        }
        if ch.selection.kind == Kind.sg {
            try require(profile == Profile.xg && Kind.sgAddress(Int(ch.selection.map),
                        Int(ch.selection.msb), Int(ch.selection.lsb)))
        }
        try byte(&ch.selection.program, 0, 255)
        try byte(&ch.selection.resolution, 0, Int(Resolution.direct))
        try byte(&ch.selection.reason, 0, Int(Reason.drum))
        try tone(&ch.tone, profile: profile)
        try tone(&ch.kitTone)
        try byte(&ch.program, 0, 255)
        try byte(&ch.rhythm, 0, Profile.isXG(profile) ? 5 : 2)
        try byte(&ch.mapZero, 1, 3)
        try byte(&ch.lastLSB)
        try byte(&ch.kitProgram)
        try byte(&drum, 0, 5)
        try require(drum == 0 || ch.rhythm != 0)
        try require(ch.tone.source == .direct || ch.program < 128)
        try require(ch.selection.program < 128 || ch.tone.source == .direct)
        try byte(&ch.paramMSB)
        try byte(&ch.paramLSB)
        // Keep 0 and 1 as single and unrestricted overlap for older saves.
        // Only XG used byte 2. GS can store Limited Multi there without
        // changing the size, and XG drum assignment keeps its old encoding.
        var assignment = ch.assignment == .limited ? 2 : ch.assignment.rawValue
        try byte(&assignment, 0, 2)
        let gs = profile == Profile.auto || Profile.isGS(profile)
        ch.assignment = assignment == 2 && gs ? .limited : Assignment(rawValue: assignment)!
        try flag(&ch.nrpn)
        try flag(&ch.mono)
        try flag(&ch.randomPan)
        try word(&ch.bend, 16_383)
        try byte(&ch.bendSemitones, -24, 127)
        try byte(&ch.bendCents, 0, 99)
        try word(&ch.fine, 16_383)
        try byte(&ch.coarse)
        try byte(&ch.shift, -24, 24)
        try number(&ch.detuneHz, -13, 13)
        try byte(&ch.lowKey)
        try byte(&ch.highKey)
        try byte(&ch.dry)
        try byte(&ch.velocityDepth)
        try byte(&ch.velocityOffset)
        try byte(&ch.lowVelocity)
        try byte(&ch.highVelocity)
        try byte(&ch.lastKey, -1, 127)
        try byte(&ch.portamentoSource, -1, 127)
        for i in 0..<12 { try byte(&ch.scale[i], -64, 63) }
        for i in 0..<8 { try byte(&ch.modify[i], -64, 63) }
        try require(position - start == Self.channelSize)
    }

    // The base format only records the switch. Preserve explicit ON for
    // notes whose default depends on the SF2 layer, including edits sent
    // to a shared setup before a part starts using it.
    mutating func xgDrumOff(_ drum: inout DrumSetup) throws {
        try bits(&drum.receiveOff)
        var mask = drum.receiveOff
        while mask != 0 {
            let key = mask.trailingZeroBitCount
            try require(DrumSetup.oneShot(key) && drum.keys[key].noteOff)
            mask &= mask &- 1
        }
    }

    mutating func articulation(_ ch: inout Channel) throws {
        for i in 0..<VLControls.count {
            try byte(&ch.vlControls.sources[i], 0, 98)
            try byte(&ch.vlControls.depths[i])
        }
        try byte(&ch.vlControls.zeroes, 0, 7)
        for cc in [2, 4, 13] where ch.vlControls.zeroes & VLControls.flag(cc) != 0 {
            try require(ch.cc[cc] == 0)
        }
        ch.vlControls.refresh()
    }

    mutating func assignments(_ boards: inout XGBoards) throws {
        for slot in 0..<XGBoards.count {
            var part = boards.parts[slot]
            try byte(&part)
            try require(XGBoards.valid(Int(part)))
            if input != nil { boards.assign(slot, to: Int(part)) }
        }
    }

    mutating func vlNative(_ system: inout VLSystem) throws {
        for i in 0..<VLSystem.count {
            var value = system.data[i]
            try byte(&value)
            try require(system.set(VLSystem.start + i, Int(value)))
        }
    }

    mutating func gsUsers(_ users: inout GSUserTones) throws {
        for i in 0..<256 {
            var slot = users[i]
            try byte(&slot.map, 0, 3)
            try byte(&slot.bank, 0, 128)
            try byte(&slot.program, 0, 128)
            for j in 0..<8 { try byte(&slot.modify[j], -64, 63) }
            if input != nil { users[i] = slot }
        }
    }

    mutating func gsUserKits(_ kits: inout GSUserKits) throws {
        for i in 0..<24 { try byte(&kits.names[i], 32, 127) }
        for set in 0..<2 {
            for note in 0..<128 {
                var drum = kits[set, note]
                for j in 1...12 {
                    try byte(&drum.row[j], 0, 128)
                    try require(drum.row[j] == 128 || GSUserDrum.valid(j, Int(drum.row[j])))
                }
                if input != nil { kits[set, note] = drum }
            }
        }
    }

    mutating func gsUserEffects(_ patches: inout GSUserEffects) throws {
        for i in 0..<64 {
            var patch = patches[i]
            for field in 0...0x16 where field != 2 { try byte(&patch.bytes[field], 0, 128) }
            try require(patch.valid)
            if input != nil { patches[i] = patch }
        }
    }

    mutating func vlSources(_ slots: inout VLSlots) throws {
        for i in 0..<64 {
            try byte(&slots.banks[i], 0, 3)
            try byte(&slots.programs[i])
            try require(slots.banks[i] != 0 || slots.programs[i] == 0)
        }
    }

    mutating func muSettings(_ mu: inout MUSettings) throws {
        var map = mu.map.rawValue
        try byte(&map, 0, 2)
        mu.map = MUSettings.VoiceMap(rawValue: map)!
        try flag(&mu.lockEQ)
        try flag(&mu.receiveSystemOn)
        try flag(&mu.receiveBank)
    }

    mutating func referenceTuning(_ value: inout UInt8) throws {
        try byte(&value, 0, 255)
    }

    mutating func gsReturns(_ s: inout GSReturnSettings, _ profile: Int, _ dual: Bool, _ active: Bool) throws {
        try byte(&s.character, 0, 7)
        try byte(&s.time)
        try byte(&s.feedback)
        try byte(&s.preDelay)
        try byte(&s.reverbLPF, 0, 7)
        try byte(&s.chorusLPF, 0, 7)
        try byte(&s.delayLPF, 0, 7)
        try byte(&s.roomToChorus)
        if profile != Profile.sc55 && profile != Profile.auto { try require(s.roomToChorus == 0) }
        if !active || Profile.isXG(profile) || profile == Profile.mt32 {
            try require(s == GSReturnSettings())
        }
        if dual || !Profile.canUseGSEQ(profile) {
            try require(s.preDelay == 0 && s.delayLPF == 0)
        }
    }

    mutating func reserve(_ reservation: inout VoiceReserve, _ first: Int, _ second: Int, _ dual: Bool) throws {
        for i in 0..<32 { try byte(&reservation.limits[i], 0, 64) }
        try require(reservation.validate(first, second, dual))
    }

    mutating func drumVelocity(_ drum: inout DrumSetup) throws {
        for i in 13...91 {
            try byte(&drum.keys[i].velocityPitch, -16, 16)
            try byte(&drum.keys[i].velocityCutoff, -16, 16)
        }
    }

    mutating func kit(_ drum: inout DrumSetup) throws {
        let start = position
        try tone(&drum.tone)
        for i in 0..<128 {
            var k = drum.keys[i]
            try byte(&k.coarse, -127, 127)
            try byte(&k.fine, -64, 63)
            try byte(&k.level)
            try byte(&k.pan)
            try byte(&k.reverb)
            try byte(&k.chorus)
            try byte(&k.delay)
            try byte(&k.group)
            try byte(&k.cutoff, -64, 63)
            try byte(&k.resonance, -64, 63)
            try byte(&k.attack, -64, 63)
            try byte(&k.decay, -64, 63)
            try byte(&k.release, -64, 63)
            try flag(&k.noteOn)
            try flag(&k.noteOff)
            try flag(&k.single)
            drum.keys[i] = k
        }
        try require(position - start == Self.drumSize)
    }
}
