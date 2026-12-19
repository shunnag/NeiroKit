// SPDX-License-Identifier: MIT

// SC-88Pro owner's manual pp. 96–98 and 200. The two maps and both
// MIDI ports address the same 256 user instruments. Keep partial dumps
// across messages. A source needs a map, a variation AND a program.
struct GSUserTone: BitwiseCopyable, Equatable {
    var map: UInt8 = 0
    var bank: UInt8 = 128
    var program: UInt8 = 128
    var modify = SIMD8<Int8>()

    var source: Request? {
        guard map != 0, bank < 128, program < 128 else { return nil }
        let profile = map == 1 ? Profile.map55 : map == 2 ? Profile.sc88 : Profile.pro
        return Request(map: profile, kind: Kind.melodic, msb: Int(bank), lsb: Int(map), program: Int(program))
    }
}

extension Request {
    var userInstrument: Int? {
        guard kind == Kind.melodic, map == Profile.sc88 || map == Profile.pro,
              msb == 64 || msb == 65 else { return nil }
        return (msb - 64) * 128 + program
    }
}

struct GSUserTones: BitwiseCopyable {
    private let slots: UnsafeMutablePointer<GSUserTone>
    private var count = 0
    var edited: Bool { count != 0 }

    init(_ storage: Storage) throws {
        slots = try storage.buffer(repeating: GSUserTone(), count: 256).baseAddress!
    }

    subscript(_ index: Int) -> GSUserTone {
        get { slots[index] }
        set {
            if slots[index] == GSUserTone() { count += 1 }
            if newValue == GSUserTone() { count -= 1 }
            slots[index] = newValue
        }
    }

    mutating func reset() {
        if !edited { return }
        slots.update(repeating: GSUserTone(), count: 256)
        count = 0
    }

    mutating func copy(from other: GSUserTones) {
        if other.edited || edited { slots.update(from: other.slots, count: 256) }
        count = other.count
    }

    // Individual parameter writes are one byte each. A complete dump
    // uses a different address block (SC-88Pro pp. 193, 205).
    mutating func write(_ mid: Int, _ low: Int, _ data: Payload) -> Int? {
        let field = mid & 15
        guard mid < 32, field <= 10, data.count == 1 else { return nil }
        let index = (mid >> 4) * 128 + low
        let value = UInt8(data[0])
        switch field {
        case 0:
            guard (1...3).contains(value) else { return nil }
            self[index].map = value
        case 1: self[index].bank = value
        case 2: self[index].program = value
        default: self[index].modify[Modify.gsIndex(field - 3)] = Int8(value) - 64
        }
        return index
    }
}

extension Synth {
    mutating func gsUserInstrument(_ mid: Int, _ low: Int, _ data: Payload) {
        guard let changed = mapping.users.write(mid, low, data) else { return }
        for i in 0..<32 {
            let ch = channels + i
            let address = ch.pointee.tone
            guard address.source == .midi, address.request.userInstrument == changed else { continue }
            // Never re-run a pending bank selection or overwrite the
            // diagnostic for a later ignored program change.
            let choice = mapping.resolve(address.request, address.previousLSB, mu.map)
            ch.pointee.preset = choice.preset
            ch.pointee.user = choice.user
            if ch.pointee.selection.resolution != Resolution.retained {
                ch.pointee.selection.resolution = choice.resolution
                ch.pointee.selection.reason = choice.reason
            }
        }
    }
}
