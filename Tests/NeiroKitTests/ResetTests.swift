// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private func resetSynth(_ bank: SoundFont, _ profile: MIDIProfile, _ rate: Int = 44_100) throws -> Synthesizer {
    try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 32, configuration: .init(profile: profile))
}

@Test func resetRestoresEveryPartAndItsReceiveChannel() throws {
    let bank = try Wire.combined()
    for profile in MIDIProfile.allCases {
        let s = try resetSynth(bank, profile)
        let saved = try s.snapshot()
        for port in MIDIPort.allCases {
            for ch: UInt8 in 0...15 {
                s.send(Wire.select(8, 2, 3, channel: ch) + [0xb0 | ch, 7, 0], port: port)
            }
        }
        s.send(Wire.xgOn + Wire.xg([8, 2, 4, 22]) + Wire.xg([8, 6, 7, 2]))
        s.reset()
        #expect(try s.snapshot() == saved)
        let other = try resetSynth(bank, profile)
        for port in MIDIPort.allCases {
            for ch: UInt8 in 0...15 {
                #expect(s.selection(channel: ch, port: port) == other.selection(channel: ch, port: port))
                let keys: [UInt8] = [0x90 | ch, 36 + ch, 117]
                s.send(keys, port: port)
                other.send(keys, port: port)
            }
        }
        #expect(s.render(frames: 512) == other.render(frames: 512))
    }
}

@Test func resetKeepsPartSpecificGSDefaultMapsUntilHostReset() throws {
    let s = try resetSynth(Wire.combined(), .sc88Pro)
    s.send(Wire.gs([0x40, 0x41, 1, 1]) + Wire.gs([0x40, 0x42, 1, 2]))
    s.send(Wire.gs([0x50, 0x4f, 1, 1]) + Wire.gs([0x50, 0x40, 1, 2]))
    s.send(Wire.gsReset)
    #expect(s.selection()?.map == .sc55Map)
    #expect(s.selection(channel: 1)?.map == .sc88)
    #expect(s.selection(channel: 2)?.map == .sc88Pro)
    #expect(s.selection(channel: 9, port: .b)?.map == .sc88)
    #expect(s.selection(channel: 15, port: .b)?.map == .sc55Map)
    s.reset()
    for port in MIDIPort.allCases {
        for ch: UInt8 in 0...15 { #expect(s.selection(channel: ch, port: port)?.map == .sc88Pro) }
    }
}

@Test func resetDrumKeysAfterProgramChangesProfileSwitchesAndRestore() throws {
    let bank = try Wire.combined()
    let source = try resetSynth(bank, .xg)
    let fresh = try source.snapshot()
    for setup: UInt8 in 0..<4 {
        let base: UInt8 = 0x30 + setup
        source.send(Wire.xg([base, 42, 9, 1]) + Wire.xg([base, 81, 8, 0]))
        source.send(Wire.xg([base, 14, 2, 0]) + Wire.xg([base, 69, 0x61, 72]))
    }
    let changes = try source.snapshot()
    #expect(changes != fresh)
    let copy = try resetSynth(bank, .xg)
    try copy.restore(changes)
    for s in [source, copy] {
        s.send([0xc9, 0])
        let partial = try s.snapshot()
        #expect(partial != changes && partial != fresh)
        s.send(Wire.xgOn)
        #expect(try s.snapshot() == fresh)
        // Change the exclusive groups, then switch back to an XG kit.
        for message in [Wire.gm, Wire.gsReset, Wire.gm, Wire.xgOn] {
            let reference = try resetSynth(bank, .xg)
            reference.send(message)
            s.send(message)
            #expect(try s.snapshot() == reference.snapshot())
        }
        #expect(s.select(bank: 128, program: 0, channel: 3))
        s.send([0xb3, 99, 26, 98, 69, 6, 0])
        s.reset()
        #expect(try s.snapshot() == fresh)
    }
}

@Test func resetWhileRoomAndChorusAreActiveLeavesNoPreviousSamples() throws {
    let bank = try Fixture.bank()
    for rate in [8_000, 44_100, 96_000] {
        let s = try resetSynth(bank, .sc88Pro, rate)
        let n = rate / 5
        let start: [UInt8] = [0xb0, 91, 127, 93, 127, 0x90, 57, 120]
        for delay: UInt8 in [0, 1, 27, 127] {
            let test = Wire.gs([0x40, 1, 0x3c, delay]) + Wire.gs([0x40, 1, 0x3e, 127])
            let fresh = try resetSynth(bank, .sc88Pro, rate)
            fresh.send(test + start)
            let expected = fresh.render(frames: n)
            for warm in [n, 49] {
                s.send(start)
                _ = s.render(frames: warm)
                s.send(Wire.gsReset)
                #expect(peak(s.render(frames: 31)) == 0)
                s.send(test + start)
                var result: [Float] = []
                var offset = 0
                while offset < n {
                    let count = min(n - offset, 1 + (offset * 7) % 263)
                    result += s.render(frames: count)
                    offset += count
                }
                #expect(result.elementsEqual(expected))
            }
        }
    }
}

@Test func resetRestoresSparseAndDenseKeysIncludingExplicitDefaultValues() throws {
    let s = try resetSynth(Wire.combined(), .xg)
    let fresh = try s.snapshot()
    let keys: [UInt8] = [13, 14, 31, 32, 42, 63, 64, 81, 91, 17, 18, 46]
    for count in [1, 7, 8, 9, 12, 2] {
        for key in keys.prefix(count) {
            s.send(Wire.xg([0x32, key, 3, 7]) + Wire.xg([0x32, key, 9, 1]))
            s.send(Wire.xg([0x32, key, 2, 15]) + Wire.xg([0x32, key, 2, 127]))
        }
        #expect(try s.snapshot() != fresh)
        s.send(Wire.xg([0, 0, 0x7d, 2]))
        #expect(try s.snapshot() == fresh)
    }
    // Key 127 can also be edited through GS, including the highest bit.
    s.send(Wire.gsReset)
    let gs = try s.snapshot()
    s.send(Wire.gs([0x41, 3, 127, 4]) + Wire.gs([0x41, 3, 0, 4]))
    #expect(try s.snapshot() != gs)
    s.send(Wire.gsReset)
    #expect(try s.snapshot() == gs)
}
