// SPDX-License-Identifier: MIT
import Darwin

// VL70-m List Book, Table 7 and PLG100-VL, Table 6. The breakpoint
// belongs to the played key, even if the SoundFont remaps the sample
// to another key. The signed depth selects only one side of that key.
struct VLKeyScaling: Equatable {
    var settings = SIMD4<UInt8>(60, 64, 60, 64)

    @inline(__always)
    private func distance(_ key: Int, _ offset: Int) -> Float {
        let depth = Int(settings[offset + 1]) - 64
        let span = (Int(settings[offset]) - key) * depth
        if span <= 0 { return 0 }
        return Float(span) / (depth < 0 ? 64 : 63)
    }

    // The manuals describe direction and neutral values but give no
    // numeric curves. Use 6 dB and one filter octave per octave of the
    // keyboard at full depth. Neither operation can amplify the signal.
    @inline(__always)
    func level(_ key: Int) -> Float {
        let drop = distance(key, 0)
        return drop == 0 ? 1 : powf(10, -0.025 * drop)
    }

    @inline(__always)
    func cutoff(_ key: Int) -> Float { distance(key, 2) * 100 }
}

extension Synth {
    private func refreshVL(_ mask: UInt32) {
        guard mask != 0 else { return }
        let slots = voices.slots
        for i in voices.indices where slots[i].region != nil && slots[i].vl {
            let part = slots[i].channel
            if mask & (1 << part) != 0 {
                slots[i].update(channels[part], rate, initial: false)
            }
        }
    }

    // Native Common Part edits are shared by the VL parts in VL-XG
    // mode. An ordinary 4Ch edit may subsequently override one part.
    func vlBendAndDepth(_ low: Int, _ data: Payload) {
        guard data.count > 0, low >= 0x70, low + data.count <= 0x72 else { return }
        if low == 0x70 && !(40...88).contains(data[0]) { return }
        var changed: UInt32 = 0
        for i in 0..<16 {
            var edits = channels[i].vl
            if low == 0x70 { edits.lower = UInt8(data[0]) }
            if low + data.count == 0x72 { edits.depth = UInt8(data[data.count - 1]) }
            if edits != channels[i].vl {
                channels[i].vl = edits
                changed |= 1 << i
            }
        }
        refreshVL(changed)
    }

    func vlKeyScaling(_ low: Int, _ data: Payload) {
        guard data.count > 0, low >= 0x17, low + data.count <= 0x1b else { return }
        var scale = channels[0].vlControls.keyScaling
        for i in 0..<data.count { scale.settings[low - 0x17 + i] = UInt8(data[i]) }
        guard scale != channels[0].vlControls.keyScaling else { return }
        for i in 0..<16 { channels[i].vlControls.keyScaling = scale }
        refreshVL(0xffff)
    }
}
