// SPDX-License-Identifier: MIT
import simd

// Private entry points for the Objective-C++ block adapter. No Objective-C
// or Core MIDI objects cross into the synthesis engine.
@_cdecl("nk_midi_words")
public func receiveWords(_ handle: OpaquePointer?, _ port: UInt32, _ group: Int32,
                         _ words: UnsafeRawPointer, _ count: UInt32, _ time: UInt64) -> UInt32 {
    // Universal MIDI Packet widths include reserved types. Continuation
    // words in a SysEx packet must never be interpreted as Note On.
    let widths = SIMD16<UInt8>(1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4)
    var i = 0
    var accepted: UInt32 = 0
    while i < count {
        let word = words.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
        let type = Int(word >> 28), size = Int(widths[type])
        if i + size > count { break }
        if type == 2 && (group < 0 || Int32((word >> 24) & 15) == group) {
            let status = UInt8(truncatingIfNeeded: word >> 16)
            let a = UInt8(truncatingIfNeeded: word >> 8), b = UInt8(truncatingIfNeeded: word)
            accepted &+= UInt32(submitLive(handle, port, status, a, b, time))
        }
        i += size
    }
    return accepted
}

// One gain for the stereo pair. Instant attack and 80 ms recovery add no
// lookahead. The block owns the returned gain across render requests.
@_cdecl("nk_limit_planar")
public func limitPlanar(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                        _ count: UInt32, _ gain: Double, _ recovery: Double) -> Double {
    var i = 0, gain = gain
    let frames = Int(count)
    if gain == 1 {
        let threshold = SIMD4<Float>(repeating: 0.999)
        while i + 16 <= frames {
            var safe = SIMDMask<SIMD4<Int32>>(repeating: true)
            var k = i
            while k < i + 16 {
                safe .&= simd_abs(SIMD4<Float>.read(left + k)) .< threshold
                safe .&= simd_abs(SIMD4<Float>.read(right + k)) .< threshold
                k += 4
            }
            if !all(safe) { break }
            i += 16
        }
    }
    while i < frames {
        let l = left[i], r = right[i]
        if l.isFinite && r.isFinite {
            let peak = Double(max(abs(l), abs(r)))
            gain = gain.plusProduct(1 - gain, recovery)
            if peak * gain > 0.999 { gain = 0.999 / peak }
            left[i] = l * Float(gain)
            right[i] = r * Float(gain)
        } else {
            left[i] = 0
            right[i] = 0
        }
        i += 1
    }
    return gain
}
