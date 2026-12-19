// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private let basic: [UInt8] = mu(0x12, 0)
private let native: [UInt8] = mu(0x12, 1)
private let allParameters = Wire.xg([0, 0, 0x7f, 0])
private let routes: [MIDIMapping] = [
    .init(map: .xg, variation: 127, program: 0, target: .init(bank: 0, program: 1)),
    .init(map: .xg, variation: 126, program: 0, target: .init(bank: 8, program: 0)),
    .init(map: .xg, variation: 126, program: 2, target: nil)
]

private func mu(_ low: UInt8, _ value: UInt8, _ id: UInt8 = 0x10) -> [UInt8] {
    [0xf0, 0x43, id, 0x49, 0, 0, low, value, 0xf7]
}

private func bulk(_ address: [UInt8], _ data: [UInt8], id: UInt8 = 0, model: UInt8 = 0x49) -> [UInt8] {
    let body: [UInt8] = [0, UInt8(data.count)] + address + data
    let checksum = (0 &- body.reduce(0, &+)) & 127
    return [0xf0, 0x43, id, model] + body + [checksum, 0xf7]
}

private func makeMU(_ profile: MIDIProfile = .xg, _ rules: [MIDIMapping] = routes,
                    device: UInt8 = 0) throws -> Synthesizer {
    let config = MIDIConfiguration(profile: profile, deviceNumber: device, mappings: rules)
    return try Synthesizer(soundFont: Wire.combined(), configuration: config)
}

@Test func muCapitalUsesOnlyOptedInRulesOnBothPorts() throws {
    let s = try makeMU()
    #expect(s.selection()?.resolution == .exact)
    s.send(basic, port: .b)
    for port in MIDIPort.allCases {
        let target = try #require(s.selection(port: port))
        #expect(target.map == .xg && target.kind == .melodic)
        #expect(target.msb == 0 && target.lsb == 0 && target.program == 0)
        #expect(target.resolution == .rule && target.reason == nil)
        #expect(s.noteTarget(key: 69, velocity: 90, port: port)?.preset == routes[0].target)
        #expect(s.selection(channel: 9, port: port)?.kind == .drum)
    }
    // Even if the voice map changes between CC32 and PC, the next PC
    // must use its pending LSB. A zero-bank program is remapped now.
    s.send([0xb0, 32, 1] + native)
    #expect(s.selection()?.target == routes[1].target)
    s.send([0xc0, 0])
    #expect(s.selection()?.target?.bank == 1)
    s.send(basic)
    #expect(s.selection()?.target?.bank == 1)
    s.send(Wire.select(0, 0, 0))
    #expect(s.selection()?.target == routes[0].target)
    // An unknown bank still refers back to LSB 0, never to the internal
    // rule number or a coincidental SFX kit in the font.
    s.send(Wire.select(0, 109, 0))
    #expect(s.selection()?.reason == .unknownBank)
    #expect(s.selection()?.target?.bank == 0)
}

@Test func muCapitalHonorsSilenceExactRulesAndDirectSelection() throws {
    let s = try makeMU(.xg, routes + [.init(map: .xg, program: 0, target: nil)])
    s.send(basic)
    #expect(s.selection()?.resolution == .rule && s.selection()?.target == nil)
    s.send([0xc0, 2])
    #expect(s.selection()?.target?.program == 2)
    s.send(native)
    #expect(s.selection()?.resolution == .rule && s.selection()?.target == nil)
    #expect(s.select(bank: 0, program: 0))
    s.send(basic)
    #expect(s.selection()?.resolution == .direct)
    s.send(Wire.select(126, 0, 0))
    let kit = try #require(s.selection())
    s.send(native)
    #expect(kit.kind == .sfxKit && kit.target?.bank == 126 && s.selection() == kit)
}

@Test func muCapitalNeverInfersNativeOrBasicFromSF2BankNumbers() throws {
    let font = try Fixture.bank(Fixture.sf2(patches: [
        Fixture.piano, Wire.patch(126, 0, "XG SFX 1", high: true), Wire.patch(127, 0, "LA Piano", high: true)
    ]))
    let s = try Synthesizer(soundFont: font, configuration: .init(profile: .xg))
    for message in [native, basic] {
        s.send(message)
        #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 0))
        #expect(s.selection()?.resolution == .exact)
        s.send([0xc0, 0])
        #expect(s.selection()?.target == SoundFontAddress(bank: 0, program: 0))
    }
}

@Test func muVoiceMapSurvivesSystemOnAndResetsWithTheInstrument() throws {
    for profile: MIDIProfile in [.automatic, .xg] {
        let s = try makeMU(profile)
        s.send(Wire.xgOn + basic + Wire.gm)
        #expect(s.selection()?.map == (profile == .automatic ? .gm : .xg))
        let saved = try s.snapshot()
        let copy = try makeMU(profile)
        try copy.restore(saved)
        #expect(try copy.snapshot() == saved)
        for synth in [s, copy] {
            synth.send(Wire.xgOn)
            #expect(synth.selection()?.target == routes[0].target)
            synth.send(allParameters)
            #expect(synth.selection()?.resolution == .exact)
            synth.send(native + Wire.xgOn)
            #expect(synth.selection()?.target == routes[1].target)
            synth.reset()
            synth.send(Wire.xgOn)
            #expect(synth.selection()?.resolution == .exact)
        }
    }
}

@Test func muMessagesRequireExactDeviceAddressLengthAndProfile() throws {
    let s = try makeMU(device: 3)
    let base = try s.snapshot()
    var long = mu(0x12, 1, 0x13)
    long.insert(0, at: 8)
    var middle = mu(0x12, 0, 0x13)
    middle[5] = 1
    for message in [basic, long, middle, mu(0x12, 2, 0x13), mu(0x12, 0, 3), bulk([0, 0, 0x12], [0])] {
        s.send(message)
        #expect(try s.snapshot() == base)
    }
    let edit = mu(0x12, 0, 0x13)
    s.send(Array(edit.dropLast()))
    #expect(s.selection()?.resolution == .exact)
    s.send(0xf7)
    #expect(s.selection()?.target == routes[0].target)
    s.send(bulk([0, 0, 0x12], [1], id: 3))
    #expect(s.selection()?.target == routes[1].target)
    for profile in MIDIProfile.allCases where profile != .xg {
        let other = try makeMU(profile)
        let old = try other.snapshot()
        other.send(basic + mu(3, 0) + mu(4, 0) + bulk([0, 0, 0x12], [1]))
        #expect(try other.snapshot() == old)
    }
}

@Test func muBankSwitchGatesBothControllersAndKeepsPartSwitches() throws {
    let s = try makeMU()
    s.send(mu(4, 0) + Wire.select(64, 1, 0))
    #expect(s.selection()?.msb == 0 && s.selection()?.lsb == 0)
    s.send(Wire.xg([8, 0, 2, 1]) + [0xc0, 0])
    #expect(s.selection()?.target?.bank == 1)
    s.send(Wire.xgOn + Wire.select(0, 1, 0), port: .b)
    #expect(s.selection(port: .b)?.target?.bank == 0)
    s.send(Wire.xg([8, 0, 0x40, 0]) + mu(4, 1))
    s.send(Wire.select(0, 1, 0))
    #expect(s.selection()?.target?.bank == 0)
    s.send(Wire.select(0, 1, 0), port: .b)
    #expect(s.selection(port: .b)?.target?.bank == 1)
}

@Test func muSystemOnSwitchIgnoresOnlyGM1AndXGOn() throws {
    let s = try makeMU()
    s.send([0xc0, 2] + mu(3, 0))
    let saved = try s.snapshot()
    s.send(Wire.xgOn + Wire.gm)
    #expect(try s.snapshot() == saved)
    s.send(Wire.xg([8, 0, 3, 1]))
    #expect(s.selection()?.program == 1)
    s.send(mu(3, 1) + Wire.gm)
    #expect(s.selection()?.program == 0)
    try s.restore(saved)
    s.send(allParameters)
    #expect(s.selection()?.program == 0)
    s.send([0xc0, 2] + Wire.xgOn)
    #expect(s.selection()?.program == 0)
}

@Test func muLockPreservesMultiEQAcrossOnAndBlocksOnlyMasterEQ() throws {
    let s = try makeMU()
    s.send(Wire.xg([2, 64, 1, 70]) + mu(2, 1))
    let saved = try s.snapshot()
    let eq: [UInt8] = [2, 67, 12, 7, 1, 63, 28, 7, 0, 68, 34, 6, 0, 59, 46, 7, 0, 70, 52, 7, 0]
    for message in [Wire.gm, Wire.xgOn, Wire.xg([2, 64, 1, 60]), bulk([2, 64, 0], eq, model: 0x4c)] {
        s.send(message)
        #expect(try s.snapshot() == saved)
    }
    s.send(Wire.xg([8, 0, 0x72, 70]))
    #expect(try s.snapshot() != saved)
    s.send(Wire.xgOn)
    #expect(try s.snapshot() == saved)
    s.send(mu(2, 0) + Wire.xg([2, 64, 1, 60]) + mu(2, 1))
    #expect(try s.snapshot() != saved)
}

@Test func muBulkCommitsOnlyAnEntireValidatedUtilityBlock() throws {
    let s = try makeMU()
    let reference = try makeMU()
    let values: [UInt8] = [0, 1, 1, 0, 0, 2, 0, 64, 1, 0]
    let saved = try s.snapshot()
    var checksum = bulk([0, 0, 0], values)
    checksum[checksum.count - 2] ^= 1
    let bad = bulk([0, 0, 0], Array(values.dropLast()) + [8])
    for message in [checksum, bad, bulk([0, 0, 0], Array(values.dropLast())),
                    bulk([0, 0, 2], values), bulk([0, 0, 0x12], [1, 0])] {
        s.send(message)
        #expect(try s.snapshot() == saved)
    }
    s.send(bulk([0, 0, 0], values) + bulk([0, 0, 0x12], [0]))
    reference.send(mu(2, 1) + mu(3, 0) + mu(4, 0) + basic)
    #expect(try s.snapshot() == reference.snapshot())
    #expect(try s.snapshot() != saved)
}

@Test func muMapChangesOnlyFutureNotesAndLiveMatchesSerial() throws {
    let bank = try Wire.combined()
    let ready = try bank.preparing([.init(bank: 0, program: 0), .init(bank: 0, program: 1),
                                    .init(bank: 0, program: 2), .init(bank: 8, program: 0)])
    let config = MIDIConfiguration(profile: .xg, mappings: routes)
    let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
    let serial = try Synthesizer(soundFont: bank, configuration: config)
    let direct = try Synthesizer(soundFont: bank, configuration: .init(profile: .xg))
    for s in [direct, serial] { s.send([0x90, 69, 109]) }
    #expect(live.send(0x90, 69, 109))
    for frames in [79, 127, 257] {
        if frames == 127 {
            #expect(live.sendSystemExclusive(basic))
            serial.send(basic)
        }
        if frames == 257 {
            #expect(live.send(0x90, 65, 117))
            serial.send([0x90, 65, 117])
            direct.send([0xc0, 1, 0x90, 65, 117])
        }
        var actual = [Float](repeating: .nan, count: frames * 2)
        actual.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(actual == serial.render(frames: frames))
        #expect(actual == direct.render(frames: frames))
        #expect(peak(actual) > 0)
    }
    #expect(live.overruns == 0)
}
