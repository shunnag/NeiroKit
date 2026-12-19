// SPDX-License-Identifier: MIT

// SC-88Pro owner's manual pp. 102–105, 199–200. The user set is
// persistent MIDI data. Its two drum setups on each port are working
// copies and can still receive independent 41 / 51 edits.
struct GSUserDrum: BitwiseCopyable, Equatable {
    // 128 means no write. The remaining lanes are the DT1 row numbers.
    var row = SIMD16<UInt8>(repeating: 128)

    static func valid(_ field: Int, _ value: Int) -> Bool {
        switch field {
        case 7, 8: value < 2
        case 10: (1...3).contains(value)
        default: value < 128
        }
    }

    func playBase(_ input: Int) -> Int { row[12] == 128 ? input : Int(row[12]) }

    func apply(_ field: Int, _ note: Int, to key: inout DrumKey) {
        let value = row[field]
        if value == 128 { return }
        switch field {
        case 1: key.coarse = Int8(Int(value) - playBase(note))
        case 2: key.level = value
        case 3: key.group = value
        case 4: key.pan = value
        case 5: key.reverb = value
        case 6: key.chorus = value
        case 7: key.noteOff = value != 0
        case 8: key.noteOn = value != 0
        case 9: key.delay = value
        default: break
        }
    }

    func source(_ map: Int) -> Request? {
        if row[10] == 128 && row[11] == 128 && row[12] == 128 {
            return Request(map: map, kind: Kind.drum)
        }
        guard row[10] != 128, row[11] != 128, row[12] != 128 else { return nil }
        let profile = row[10] == 1 ? Profile.map55 : row[10] == 2 ? Profile.sc88 : Profile.pro
        return Request(map: profile, kind: Kind.drum, lsb: Int(row[10]), program: Int(row[11]))
    }
}

extension Request {
    var userDrumSet: Int? {
        guard kind == Kind.drum, map == Profile.sc88 || map == Profile.pro,
              program == 64 || program == 65, msb == 0 else { return nil }
        return program - 64
    }
}

extension ToneAddress {
    var userSet: Int? { percussion == .gsUser ? request.userDrumSet : nil }
}

struct GSUserKits: BitwiseCopyable {
    private let keys: UnsafeMutablePointer<GSUserDrum>
    private var first: UInt128 = 0, second: UInt128 = 0
    var names = SIMD32<UInt8>(repeating: 32)
    var edited: Bool { first != 0 || second != 0 || names != SIMD32<UInt8>(repeating: 32) }

    init(_ storage: Storage) throws {
        keys = try storage.buffer(repeating: GSUserDrum(), count: 256).baseAddress!
    }

    func mask(_ set: Int) -> UInt128 { set == 0 ? first : second }

    subscript(_ set: Int, _ note: Int) -> GSUserDrum {
        get { keys[set * 128 + note] }
        set {
            keys[set * 128 + note] = newValue
            if newValue != GSUserDrum() {
                if set == 0 { first |= 1 << note }
                else { second |= 1 << note }
            }
        }
    }

    mutating func reset() {
        if !edited { return }
        keys.update(repeating: GSUserDrum(), count: 256)
        first = 0
        second = 0
        names = .init(repeating: 32)
    }

    mutating func copy(from other: GSUserKits) {
        if edited || other.edited { keys.update(from: other.keys, count: 256) }
        first = other.first
        second = other.second
        names = other.names
    }

    mutating func write(_ set: Int, _ field: Int, _ low: Int, _ data: Payload) -> Bool {
        guard set < 2, field <= 12 else { return false }
        if field == 0 {
            guard low == 0, data.count == 12 else { return false }
            for i in 0..<12 where data[i] < 32 { return false }
            for i in 0..<12 { names[set * 12 + i] = UInt8(data[i]) }
            return true
        }
        guard data.count == 1, GSUserDrum.valid(field, data[0]) else { return false }
        self[set, low].row[field] = UInt8(data[0])
        return true
    }

    func load(_ set: Int, into kit: Kit) {
        var pending = mask(set)
        while pending != 0 {
            let note = pending.trailingZeroBitCount
            pending &= pending &- 1
            let drum = self[set, note]
            for field in 1...9 { drum.apply(field, note, to: &kit.pointee.keys[note]) }
            kit.pointee.invalidateKey(note)
        }
    }
}

extension ToneMap {
    // A channel selection has one anchor for the shared setup. Resolve
    // each strike independently, including when there is no Standard kit.
    func userKit(_ set: Int, _ map: Int) -> Choice {
        if let anchor = bank.find(128, 0) {
            return Choice(anchor, Resolution.alias, percussion: .gsUser)
        }
        var pending = userKits.mask(set)
        while pending != 0 {
            var key = pending.trailingZeroBitCount
            pending &= pending &- 1
            if let anchor = userDrum(set, map, &key) {
                return Choice(anchor, Resolution.alias, percussion: .gsUser)
            }
        }
        return .retain(Reason.missing)
    }

    func userDrum(_ set: Int, _ map: Int, _ note: inout Int) -> Tone? {
        let drum = userKits[set, note]
        guard let source = drum.source(map) else { return nil }
        let choice = gsSource(source)
        guard let base = choice.preset else { return nil }
        note = drum.playBase(note)
        if choice.percussion == .gsShared && base.pointee.gsKit.needs(note) { return sharedGS }
        if choice.percussion == .gsDance { return danceKit(base, note) }
        return base
    }
}

extension Synth {
    mutating func gsUserKit(_ mid: Int, _ low: Int, _ data: Payload) {
        let set = mid >> 4, field = mid & 15
        guard mapping.userKits.write(set, field, low, data) else { return }
        // Source rows affect future strikes. Updating another field must
        // not erase the live edits of any listener, or restart a voice.
        if field == 0 || field == 10 || field == 11 { return }
        for i in 0..<4 where sharedDrums[i].tone.userSet == set {
            let drum = mapping.userKits[set, low]
            drum.apply(field == 12 ? 1 : field, low, to: &sharedDrums[i].keys[low])
            sharedDrums[i].invalidateKey(low)
        }
    }
}
