// SPDX-License-Identifier: MIT
// Fault injection is compiled only into this single-threaded test executable.
import NeiroCore

@main
enum HostChecks {
    static func checkIntegerMix(_ bank: OpaquePointer) {
        let reference = neiro_synth_create(bank, 44_000, 8)!
        let synth = neiro_synth_create(bank, 44_000, 8)!
        defer {
            neiro_synth_free(synth)
            neiro_synth_free(reference)
        }
        for handle in [reference, synth] { neiro_synth_send(handle, [0x90, 69, 127], 3) }
        let initial: [Int32] = [17_000_001, .min + 1, .max - 1]
        var raw = [Float](repeating: 0, count: 154)
        var mixed = [Int32](repeating: 0, count: 154)
        for gain: Float in [1, 16, 300_000, .greatestFiniteMagnitude, .nan, .infinity] {
            Instrument(reference).pointee.gain = gain
            Instrument(synth).pointee.gain = gain
            for frames in [1, 4, 13, 63, 64, 77] {
                for i in 0..<(frames * 2) { mixed[i] = initial[i % 3] }
                neiro_synth_render(reference, &raw, frames)
                neiro_synth_mix_i32(synth, &mixed, frames)
                for i in 0..<(frames * 2) {
                    var value = Double(initial[i % 3])
                    if !raw[i].isNaN { value += (Double(raw[i]) * 32_768).rounded() }
                    let limited = min(Double(Int32.max), max(Double(Int32.min), value))
                    precondition(mixed[i] == Int32(limited))
                }
            }
        }
    }

    static func checkLive(_ bank: OpaquePointer) {
        var info = NeiroErrorInfo()
        var preset = NeiroPresetAddress()
        Storage.rejectNextAllocation = true
        // The planning pass uses no region or PCM allocation from Storage.
        let bytes = neiro_bank_required_sample_bytes(bank, &preset, 1, &info)
        precondition(bytes > 0 && bytes <= 4096 && info.code == NEIRO_OK)
        precondition(neiro_bank_prepare(bank, &preset, 1, bytes - 1, &info) == nil)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        precondition(neiro_bank_prepare(bank, &preset, 1, 4096, &info) == nil)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let prepared = neiro_bank_prepare(bank, &preset, 1, 4096, &info)!
        let owned = neiro_synth_create(prepared, 48_000, 32)!
        neiro_bank_free(prepared)
        var missing = NeiroPresetAddress(bank: 1, program: 9)
        precondition(neiro_live_create(owned, &missing, &info) == nil)
        precondition(info.code == NEIRO_ERROR_MISSING_PRESET)
        Storage.rejectNextAllocation = true
        precondition(neiro_live_create(owned, &preset, &info) == nil)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let live = neiro_live_create(owned, &preset, &info)!
        defer { neiro_live_free(live) }

        // The first event, a wrapped sample, control changes and panic
        // must not request any more storage from the engine.
        var stereo = [Float](repeating: 0, count: 256)
        Storage.rejectNextAllocation = true
        precondition(neiro_live_send(live, 0, 0x90, 69, 127, 1) == 1)
        for i: UInt8 in 0..<20 {
            precondition(neiro_live_send(live, 0, 0xe0, i, 66, 1) == 1)
            neiro_live_render(live, &stereo, 128, 1)
        }
        precondition(neiro_live_send(live, 0, 0x80, 69, 0, 1) == 1)
        neiro_live_render(live, &stereo, 128, 1)
        neiro_live_panic(live)
        stereo.withUnsafeMutableBufferPointer {
            let first = $0.baseAddress!
            neiro_live_render_planar(live, first, first + 128, 128, 1)
        }
        TuningChecks.run(live)
        MIDI2InputChecks.run(live)
        PacketInputChecks.run(live)
        precondition(Storage.rejectNextAllocation)
        Storage.rejectNextAllocation = false
    }

    static func main() {
        precondition(CommandLine.arguments.count == 2)
        let path = CommandLine.arguments[1]
        var info = NeiroErrorInfo()
        Storage.rejectNextAllocation = true
        precondition(neiro_bank_open_ex(path, NEIRO_BANK_COPY.rawValue, &info) == nil)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let bank = neiro_bank_open_ex(path, NEIRO_BANK_COPY.rawValue, &info)!
        precondition(info.code == NEIRO_OK)
        Storage.rejectNextAllocation = true
        precondition(Tables.shared == nil)
        precondition(Tables.shared != nil)
        checkIntegerMix(bank)
        SystemPhaserChecks.run()
        SystemRoomChecks.run()
        GateChecks.run()
        Storage.rejectNextAllocation = true
        precondition(neiro_synth_create_ex(bank, 44_000, 8, &info) == nil)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let synth = neiro_synth_create_ex(bank, 44_000, 8, &info)!
        defer { neiro_synth_free(synth) }
        precondition(info.code == NEIRO_OK)
        precondition(neiro_live_create(synth, nil, &info) == nil)
        precondition(info.code == NEIRO_ERROR_ARGUMENT)
        checkLive(bank)
        InputRefreshChecks.run(bank)
        neiro_bank_free(bank)

        neiro_synth_send(synth, [0xb0, 7, 127, 0x90, 69, 127], 6)
        var rule = NeiroMappingRule()
        Storage.rejectNextAllocation = true
        precondition(neiro_synth_configure_ex(synth, NEIRO_GM.rawValue, 0, &rule, 1, &info) == 0)
        precondition(info.code == NEIRO_ERROR_OUT_OF_MEMORY && info.rule_index == -1)
        precondition(neiro_synth_active_voices(synth) == 1)

        let size = neiro_synth_snapshot_size(synth)
        var state = [UInt8](repeating: 0, count: size)
        Storage.rejectNextAllocation = true
        precondition(neiro_synth_snapshot(synth, &state, size) == 0)
        precondition(neiro_synth_active_voices(synth) == 1)
        precondition(neiro_synth_snapshot(synth, &state, size) == size)
        Storage.rejectNextAllocation = true
        precondition(neiro_synth_restore(synth, state, size) == 0)
        precondition(neiro_synth_active_voices(synth) == 1)

        // At the sample's native rate, frame 25 is the positive peak.
        var block = [Float](repeating: 0, count: 50)
        neiro_synth_render(synth, &block, 25)
        var mix: [Int32] = [123, -456]
        neiro_synth_mix_i32(synth, &mix, 1)
        precondition(abs(mix[0] - 123 - 5793) <= 1 && abs(mix[1] + 456 - 5793) <= 1)
        let saved = mix
        Instrument(synth).pointee.gain = .nan
        neiro_synth_mix_i32(synth, &mix, 1)
        precondition(mix == saved)
        Instrument(synth).pointee.gain = .infinity
        neiro_synth_mix_i32(synth, &mix, 1)
        precondition(mix == [.max, .max])
        Instrument(synth).pointee.gain = -.infinity
        neiro_synth_mix_i32(synth, &mix, 1)
        precondition(mix == [.min, .min])
        print("Allocation failures, reference level and non-finite mixer contributions passed")
        InterpolationChecks.run()
        VoiceChecks.run()
        ReleaseChecks.run()
        #if arch(arm64)
        PairChecks.run()
        MixPairChecks.run()
        VibratoPairChecks.run()
        #endif
    }
}
