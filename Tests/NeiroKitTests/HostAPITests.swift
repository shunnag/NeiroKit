// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

@Test func cProfileNumbersAndEmptyHandles() {
    #expect(NEIRO_VERSION_MAJOR > 0 || NEIRO_VERSION_MINOR > 6 ||
            (NEIRO_VERSION_MINOR == 6 && NEIRO_VERSION_PATCH >= 1))
    let codes = [NEIRO_AUTO, NEIRO_GM, NEIRO_SC55, NEIRO_SC55_MAP, NEIRO_SC88, NEIRO_SC88_PRO,
                 NEIRO_XG, NEIRO_MT32]
    #expect(codes.map(\.rawValue) == Array(0...7))
    var value: Float = 1
    var pcm: Int32 = 123
    neiro_synth_reset(nil)
    neiro_synth_set_gain(nil, 2)
    neiro_synth_write(nil, 0xff)
    neiro_synth_release_notes(nil)
    neiro_synth_render(nil, &value, 1)
    neiro_synth_mix_i32(nil, &pcm, 1)
    #expect(value == 1 && pcm == 123)
    #expect(neiro_synth_active_voices(nil) == 0)
    #expect(neiro_synth_selection(nil, 0, nil) == 0)
    #expect(neiro_synth_select(nil, 0, 0, 0) == 0)
    #expect(neiro_synth_configure(nil, 0, 0, nil, 0) == 0)
    neiro_synth_free(nil)
}

@Test func sharedResetAndRealtimeResetAcrossPorts() throws {
    let s = try Fixture.synth()
    for reset in [Wire.gsReset, [0xf0, 0x7e, 0x7f, 9, 1, 0xf7]] {
        s.send([0x90, 69, 127], port: .b)
        #expect(s.activeVoices == 1)
        s.send(reset)
        #expect(s.activeVoices == 0)
    }
    s.send(Wire.gs([0, 0, 127, 1]))
    s.send([0x90, 69, 127, 75])
    s.send([0x90, 70, 127, 77], port: .b)
    #expect(s.activeVoices == 2)
    s.send(0xff, port: .b)
    s.send(110)
    s.send(110, port: .b)
    #expect(s.activeVoices == 0)
}
