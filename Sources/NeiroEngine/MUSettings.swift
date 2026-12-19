// SPDX-License-Identifier: MIT

// MU100 Sound List, tables 2-2 and the capital voice lists. A bank
// number alone cannot distinguish an MU voice from an SFX kit or the
// MT-32 layout of a mixed SoundFont. Use only user mappings for this
// indirection, and only after a native MU Voice Map message.
struct MUSettings: Equatable {
    enum VoiceMap: UInt8 {
        case basic, native, unspecified

        var variation: Int {
            switch self {
            case .basic: 127
            case .native: 126
            case .unspecified: 0
            }
        }
    }

    var map = VoiceMap.unspecified
    var lockEQ = false
    var receiveSystemOn = true
    var receiveBank = true
}

extension Request {
    var capital: Bool { map == Profile.xg && kind == Kind.melodic && msb == 0 && lsb == 0 }
}

extension Synth {
    mutating func muParameter(_ low: Int, _ value: Int) {
        guard value <= 1 else { return }
        switch low {
        case 2: mu.lockEQ = value != 0
        case 3: mu.receiveSystemOn = value != 0
        case 4: mu.receiveBank = value != 0
        case 0x12:
            let map: MUSettings.VoiceMap = value == 0 ? .basic : .native
            if map == mu.map { return }
            mu.map = map
            // Rebind the selected tone, leaving any pending bank select
            // and currently sounding voices alone. This also covers a
            // song starting on the reset piano with no program change.
            for i in 0..<32 {
                let address = channels[i].tone
                if address.source != .midi || !address.request.capital { continue }
                let choice = mapping.resolve(address.request, address.previousLSB, map)
                channels[i].preset = choice.preset
                channels[i].selection.resolution = choice.resolution
                channels[i].selection.reason = choice.reason
            }
        default: break
        }
    }

    // Envelope and checksum were validated by xgBulk. Accept a complete
    // block only, including the ranges of ignored utility fields.
    func validMUBlock(_ data: Payload) -> Bool {
        guard data.count == 10 else { return false }
        for i in 0...4 where data[i] > 1 { return false }
        return data[5] <= 4 && data[6] <= 15 && (40...88).contains(data[7]) &&
            data[8] <= 7 && data[9] <= 7
    }

    mutating func muBulk(_ low: Int, _ data: Payload) {
        switch low {
        case 0 where validMUBlock(data):
            for i in 2...4 { muParameter(i, data[i]) }
        case 0x12 where data.count == 1:
            muParameter(low, data[0])
        default: break
        }
    }
}
