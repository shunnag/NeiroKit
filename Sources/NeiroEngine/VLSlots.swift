// SPDX-License-Identifier: MIT

// PLG100-VL MIDI Data Format, table 10, pp. 44–45. Each of the 64
// Internal voices can name one factory or Custom voice as its source.
// A blank slot has no implied source. Store only the address, never
// the vendor-specific element data, names or effects in a voice dump.
struct VLSlots: Equatable {
    var banks = SIMD64<UInt8>()
    var programs = SIMD64<UInt8>()

    func source(_ slot: Int) -> (bank: Int, program: Int)? {
        guard slot < 64 && banks[slot] != 0 else { return nil }
        return (Int(banks[slot]) - 1, Int(programs[slot]))
    }

    // Device, size and checksum of the enclosing message were checked
    // before dispatch. The data begins with eight printable name bytes.
    mutating func receive(_ slot: Int, _ data: Payload) -> Bool {
        guard slot < 64, data.count == 0xa3, data[9] <= 2, data[59] <= 2 else { return false }
        for i in 0..<8 where data[i] < 0x20 { return false }
        let bank = UInt8(data[59] + 1), program = UInt8(data[60])
        guard banks[slot] != bank || programs[slot] != program else { return false }
        banks[slot] = bank
        programs[slot] = program
        return true
    }
}

extension Synth {
    mutating func vlInternalVoice(_ slot: Int, _ data: Payload) {
        guard mapping.vlSlots.receive(slot, data) else { return }
        // Only subsequent notes use a new source. A bank select still
        // waiting for Program Change belongs to a different request.
        for i in 0..<32 {
            let address = channels[i].tone
            let request = address.request
            if address.source != .midi || request.kind != Kind.vl || request.msb != 33 ||
                request.lsb != 3 || request.program != slot { continue }
            let choice = mapping.resolve(request, address.previousLSB, mu.map)
            channels[i].preset = choice.preset
            channels[i].selection.resolution = choice.resolution
            channels[i].selection.reason = choice.reason
        }
    }
}
