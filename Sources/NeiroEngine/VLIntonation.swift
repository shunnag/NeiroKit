// SPDX-License-Identifier: MIT

// VL70-m List Book, MIDI Data Format, Native Format and Table 7.
// Native 57h ignores the part nibble in VL-XG mode. Model 4Ch does not.
// Mirror the part controls so that a native edit can be sent before a
// program change and need never spill over onto an ordinary XG voice.
struct VLIntonation: Equatable {
    var scale = SIMD16<Int8>()
    var pitch = XGPitchEG()
}

extension Synth {
    func vlPartPitch(_ low: Int, _ data: Payload) {
        // A series must stay within one group. Validate the entire
        // common part block before applying the fields we implement.
        let block = low == 0x30 && data.count == 0x3f
        if block {
            for i in 0...16 where i != 4 && i != 14 && data[i] > 1 { return }
            guard (40...88).contains(data[0x4d - low]), data[0x59 - low] <= 95,
                  (40...88).contains(data[0x5a - low]), data[0x67 - low] <= 1 else { return }
        }
        let end = low + data.count
        let scale = low >= 0x41 && end <= 0x4d
        let pitch = low >= 0x69 && end <= 0x6d
        guard block || scale || pitch else { return }
        var retune: UInt16 = 0
        for part in 0..<16 {
            var next = channels[part].vlTuning
            if block || scale {
                for i in (block ? 0x41 : low)..<(block ? 0x4d : end) {
                    next.scale[i - 0x41] = Int8(data[i - low] - 64)
                }
                if next.scale != channels[part].vlTuning.scale { retune |= 1 << part }
            }
            if block || pitch {
                for i in (block ? 0x69 : low)..<(block ? 0x6d : end) {
                    next.pitch.data[i - 0x69] = UInt8(data[i - low])
                }
            }
            channels[part].vlTuning = next
        }
        // Notes keep their original VL identity through later bank changes.
        // A pitch envelope samples its parameters at key-on and damping.
        guard retune != 0 else { return }
        let slots = voices.slots
        for i in voices.indices where slots[i].region != nil && slots[i].vl {
            let part = slots[i].channel
            if retune & (1 << part) != 0 {
                slots[i].update(channels[part], rate, initial: false, fields: ControlChanges.pitch)
            }
        }
    }
}
