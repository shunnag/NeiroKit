// SPDX-License-Identifier: MIT
import NeiroCore

// Implement the existing C entry points directly. The public header stays
// usable by a C or C++ host without Swift C++ interoperability settings.
typealias Instrument = UnsafeMutablePointer<Synth>

@_cdecl("neiro_synth_create")
public func createSynth(_ bank: OpaquePointer?, _ rate: Double, _ polyphony: UInt32) -> OpaquePointer? {
    createSynthReporting(bank, rate, polyphony, nil)
}

@_cdecl("neiro_synth_create_ex")
public func createSynthReporting(_ source: OpaquePointer?, _ rate: Double, _ polyphony: UInt32,
                                 _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        guard let source else { throw Failure(NEIRO_ERROR_ARGUMENT, "Missing bank") }
        guard (8000...384_000).contains(rate), (1...1024).contains(polyphony) else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Expected 8000-384000 Hz and 1-1024 voices")
        }
        let bank = UnsafePointer<Bank>(source).pointee
        let storage = Storage(parent: bank.storage.takeUnretainedValue())
        return try storage.handle(Synth(bank, rate, Int(polyphony), storage: storage))
    }
}

@_cdecl("neiro_synth_free")
public func freeSynth(_ handle: OpaquePointer?) {
    guard let handle else { return }
    Instrument(handle).pointee.storage.release()
}

@_cdecl("neiro_synth_reset")
public func resetSynth(_ handle: OpaquePointer?) {
    guard let handle else { return }
    Instrument(handle).pointee.reset()
}

@_cdecl("neiro_synth_configure")
public func configureSynth(_ handle: OpaquePointer?, _ profile: UInt32, _ device: UInt32,
                           _ rules: UnsafePointer<NeiroMappingRule>?, _ count: Int) -> Int32 {
    configureSynthReporting(handle, profile, device, rules, count, nil)
}

@_cdecl("neiro_synth_configure_ex")
public func configureSynthReporting(_ handle: OpaquePointer?, _ profile: UInt32, _ device: UInt32,
                                    _ rules: UnsafePointer<NeiroMappingRule>?, _ count: Int,
                                    _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> Int32 {
    configureSynthOptions(handle, profile, device, rules, count, 0, info)
}

@_cdecl("neiro_synth_configure_options")
public func configureSynthOptions(_ handle: OpaquePointer?, _ profile: UInt32, _ device: UInt32,
                                  _ rules: UnsafePointer<NeiroMappingRule>?, _ count: Int, _ options: UInt32,
                                  _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> Int32 {
    attempt(info, 0) {
        guard let handle else { throw Failure(NEIRO_ERROR_ARGUMENT, "Missing synthesizer") }
        let vl = UInt32(NEIRO_VL_GM_FALLBACK.rawValue)
        let edges = UInt32(NEIRO_EXTEND_MELODIC_RANGE.rawValue)
        let breath = UInt32(NEIRO_VL_BREATH_PRESSURE.rawValue)
        guard options & ~(vl | edges | breath) == 0 else { throw Failure(NEIRO_ERROR_ARGUMENT, "Unknown MIDI configuration option") }
        try Instrument(handle).pointee.configure(profile, device, rules, count,
                                                 useGMForMissingVL: options & vl != 0,
                                                 extendMelodicRange: options & edges != 0,
                                                 useBreathForVLPressure: options & breath != 0)
        return 1
    }
}

@_cdecl("neiro_synth_selection")
public func selection(_ handle: OpaquePointer?, _ part: UInt32, _ output: UnsafeMutablePointer<NeiroSelection>?) -> Int32 {
    guard let handle, part < 32, let output else { return 0 }
    let ch = Instrument(handle).pointee.channels[Int(part)]
    output.pointee = ch.selection
    if let p = ch.preset {
        output.pointee.bank = UInt16(p.pointee.bank)
        output.pointee.preset = UInt16(p.pointee.program)
        output.pointee.has_preset = 1
    }
    return 1
}

@_cdecl("neiro_synth_note_target")
public func noteTarget(_ handle: OpaquePointer?, _ part: UInt32, _ key: UInt32, _ velocity: UInt32,
                       _ output: UnsafeMutablePointer<NeiroNoteTarget>?) -> Int32 {
    guard let handle, part < 32, key < 128, (1...127).contains(velocity), let output else { return 0 }
    let synth = Instrument(handle)
    let ch = synth.pointee.channels[Int(part)]
    guard let (tone, k, v) = synth.pointee.noteTarget(ch, Int(part), Int(key), Int(velocity)) else { return 0 }
    var found = false
    tone.pointee.play(key: k, velocity: v) { _ in found = true; return false }
    guard found else { return 0 }
    output.pointee = NeiroNoteTarget(bank: UInt16(tone.pointee.bank), preset: UInt16(tone.pointee.program),
                                     key: UInt8(k), velocity: UInt8(v))
    return 1
}

@_cdecl("neiro_synth_select")
public func selectPreset(_ handle: OpaquePointer?, _ part: UInt32, _ bank: UInt32, _ program: UInt32) -> Int32 {
    guard let handle, part < 32,
          let p = Instrument(handle).pointee.bank.find(Int(bank), Int(program)) else { return 0 }
    Instrument(handle).pointee.select(Int(part), p)
    return 1
}

@_cdecl("neiro_synth_set_gain")
public func setGain(_ handle: OpaquePointer?, _ gain: Float) {
    guard let handle, gain.isFinite else { return }
    Instrument(handle).pointee.gain = gain.clamped(0, 16)
}

@_cdecl("neiro_synth_active_voices")
public func activeVoices(_ handle: OpaquePointer?) -> Int {
    guard let handle else { return 0 }
    let voices = Instrument(handle).pointee.voices
    var count = 0
    for i in voices.indices where voices.slots[i].region != nil { count += 1 }
    return count
}

@_cdecl("neiro_synth_write")
public func writeByte(_ handle: OpaquePointer?, _ byte: UInt8) {
    writePort(handle, 0, byte)
}

@_cdecl("neiro_synth_send")
public func sendBytes(_ handle: OpaquePointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) {
    sendPort(handle, 0, bytes, count)
}

@_cdecl("neiro_synth_write_port")
public func writePort(_ handle: OpaquePointer?, _ port: UInt32, _ byte: UInt8) {
    guard let handle, port < 2 else { return }
    Instrument(handle).pointee.write(Int(port), byte)
}

@_cdecl("neiro_synth_send_port")
public func sendPort(_ handle: OpaquePointer?, _ port: UInt32, _ bytes: UnsafePointer<UInt8>?, _ count: Int) {
    guard let handle, port < 2, let bytes, count > 0 else { return }
    let synth = Instrument(handle)
    for i in 0..<count { synth.pointee.write(Int(port), bytes[i]) }
}

// The host is a separate producer of complete messages, not a byte
// arriving on the monitored link. Leave MIDIStream and sensing untouched.
@_cdecl("neiro_synth_send_channel")
public func sendChannel(_ handle: OpaquePointer?, _ port: UInt32, _ status: UInt8,
                        _ first: UInt8, _ second: UInt8) -> Int32 {
    guard let handle, port < 2, status >= 0x80, status < 0xf0,
          first < 128, second < 128, status & 0xe0 != 0xc0 || second == 0 else { return 0 }
    Instrument(handle).pointee.message(Int(port), Int(status), Int(first), Int(second))
    return 1
}

@_cdecl("neiro_synth_release_notes")
public func releaseNotes(_ handle: OpaquePointer?) {
    guard let handle else { return }
    let synth = Instrument(handle)
    for i in 0..<32 { synth.pointee.release(i, ignorePedals: true) }
}

@_cdecl("neiro_synth_advance")
public func advance(_ handle: OpaquePointer?, _ frames: Int) {
    guard let handle else { return }
    Instrument(handle).pointee.advance(frames)
}

@_cdecl("neiro_synth_render")
public func renderStereo(_ handle: OpaquePointer?, _ pcm: UnsafeMutablePointer<Float>?, _ frames: Int) {
    guard let handle, let pcm, frames > 0 else { return }
    Instrument(handle).pointee.render(pcm, pcm + 1, frames, stride: 2, add: false)
}

@_cdecl("neiro_synth_render_planar")
public func renderPlanar(_ handle: OpaquePointer?, _ left: UnsafeMutablePointer<Float>?,
                         _ right: UnsafeMutablePointer<Float>?, _ frames: Int) {
    guard let handle, let left, let right else { return }
    Instrument(handle).pointee.render(left, right, frames, stride: 1, add: false)
}

@_cdecl("neiro_synth_mix_f32")
public func mixStereo(_ handle: OpaquePointer?, _ pcm: UnsafeMutablePointer<Float>?, _ frames: Int) {
    guard let handle, let pcm, frames > 0 else { return }
    Instrument(handle).pointee.render(pcm, pcm + 1, frames, stride: 2, add: true)
}

@_cdecl("neiro_synth_mix_planar")
public func mixPlanar(_ handle: OpaquePointer?, _ left: UnsafeMutablePointer<Float>?,
                      _ right: UnsafeMutablePointer<Float>?, _ frames: Int) {
    guard let handle, let left, let right else { return }
    Instrument(handle).pointee.render(left, right, frames, stride: 1, add: true)
}

@_cdecl("neiro_synth_mix_i32")
public func mixInteger(_ handle: OpaquePointer?, _ pcm: UnsafeMutablePointer<Int32>?, _ frames: Int) {
    guard let handle, let pcm else { return }
    Instrument(handle).pointee.mix(pcm, frames)
}
