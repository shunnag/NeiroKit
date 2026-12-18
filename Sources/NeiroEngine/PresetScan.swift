// SPDX-License-Identifier: MIT
import NeiroCore

// A scan borrows caller storage only during the call. No tracking code is
// needed on the audio path, and a single voice suffices for the parser.
struct PresetMarks {
    let first: Tone
    let flags: UnsafeMutablePointer<UInt8>

    func include(_ tone: Tone?) {
        if let tone { flags[tone - first] = 1 }
    }

    func selections(_ synth: Instrument) {
        for i in 0..<32 { include(synth.pointee.channels[i].preset) }
    }

    func note(_ synth: Instrument, _ input: Int, _ key: Int, _ velocity: Int) {
        var parts = synth.pointee.receivers[input]
        while parts != 0 {
            let i = parts.trailingZeroBitCount
            parts &= parts &- 1
            let ch = synth.pointee.channels[i]
            if ch.receive[.notes] {
                include(synth.pointee.noteTarget(ch, i, key, velocity)?.0)
            }
        }
    }
}

@_cdecl("neiro_synth_scan_presets")
public func scanPresets(_ handle: OpaquePointer?, _ port: UInt32, _ bytes: UnsafePointer<UInt8>?,
                        _ count: Int, _ flags: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int32 {
    guard let handle, port < 2, let flags, count >= 0, bytes != nil || count == 0 else { return 0 }
    let synth = Instrument(handle)
    let presets = synth.pointee.bank.presets
    guard capacity >= presets.count, let first = presets.baseAddress else { return 0 }
    let marks = PresetMarks(first: first, flags: flags)
    if count == 0 {
        synth.pointee.mapping.markRuleTargets(marks)
        marks.selections(synth)
        return 1
    }

    // Observe the same stream state as Synth.write. Realtime bytes can
    // interrupt running status. A single SMF escape can contain several
    // messages and an exclusive can span multiple packets.
    let port = Int(port)
    let stream = synth.pointee.streams + port
    for i in 0..<count {
        let b = bytes![i]
        let status = stream.pointee.running
        if b > 0 && b < 128 && status & 0xf0 == 0x90 && stream.pointee.pending {
            marks.note(synth, (port << 4) | (status & 15), stream.pointee.first, Int(b))
        }
        synth.pointee.write(port, b)
        if b == 0xf7 || b == 0xff || (b < 128 && status & 0xf0 == 0xc0) {
            marks.selections(synth)
        }
    }
    return 1
}
