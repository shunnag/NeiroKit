// SPDX-License-Identifier: MIT
import Foundation
import NeiroCore
import NeiroKit
import Testing

private let pianoSlot = SoundFontAddress(bank: 0, program: 0)
private let drumSlot = SoundFontAddress(bank: 128, program: 0)

private func sound(_ bank: SoundFont, _ slot: SoundFontAddress, _ key: UInt8,
                   _ velocity: UInt8 = 100) throws -> [Float] {
    let synth = try Synthesizer(soundFont: bank, sampleRate: 48_000)
    try #require(synth.select(bank: slot.bank, program: slot.program))
    synth.send([0x90, key, velocity])
    return synth.render(frames: 960)
}

private func layer(_ lo: Int, _ hi: Int, _ quiet: Int = 1, _ loud: Int = 127,
                   _ sample: Int = 0) -> Fixture.Zone {
    .init(generators: [(43, lo + hi * 256), (44, quiet + loud * 256)] + Fixture.base + [(53, sample)])
}

private func donorBank(_ layers: [Fixture.Zone]) throws -> SoundFont {
    try Fixture.bank(Fixture.sf2(depth: 24, cycles: 3, patches: [Fixture.piano], zones: layers))
}

@Test func overlayPreservesBaseAroundSmallKeyAndVelocityRanges() throws {
    let base = try Fixture.bank()
    let donor = try donorBank([layer(53, 67, 35, 60), layer(60, 72, 81, 127, 1)])
    let entries = try SoundFontImport.parseList("0:0")
    let result = try base.overlaying(presets: entries, from: donor)
    for (key, v): (UInt8, UInt8) in [(52, 60), (53, 34), (53, 35), (60, 60), (60, 61),
                                     (60, 80), (60, 81), (68, 60), (72, 127), (73, 90)] {
        let expected = donor.hasRegion(at: pianoSlot, key: key, velocity: v) ? donor : base
        let actual = try sound(result, pianoSlot, key, v)
        #expect(try actual == sound(expected, pianoSlot, key, v))
    }
}

@Test func overlayPreservesDrumPitchWhenMovingOnlyOneKey() throws {
    let base = try Fixture.bank()
    let donor = try donorBank([layer(48, 48), layer(49, 49, 1, 127, 1)])
    let entries = try SoundFontImport.parseList("0:0=128:0")
    let result = try base.overlaying(presets: entries, from: donor,
                                      keys: [.init(source: 48, destination: 36)])
    let kick = try sound(donor, pianoSlot, 48)
    #expect(peak(kick) > 0)
    #expect(try sound(result, drumSlot, 36) == kick)
    #expect(try sound(result, drumSlot, 48) == sound(base, drumSlot, 48))
    #expect(try sound(result, drumSlot, 49) == sound(base, drumSlot, 49))
    #expect(result.decodedSampleBytes == 400)
}

@Test func overlayKeepsEveryLayerAcrossSharedVelocityBoundaries() throws {
    let bottom = [layer(0, 127), layer(0, 68, 21, 107, 1)]
    let top = [layer(0, 63, 1, 1), layer(0, 63, 64, 91), layer(54, 68, 72, 95, 1), layer(58, 127, 127)]
    let base = try Fixture.bank(Fixture.sf2(zones: bottom))
    let donor = try donorBank(top)
    let imports = try SoundFontImport.parseList("0:0")
    let mixed = try base.overlaying(presets: imports, from: donor)
    let ready = try mixed.preparing([pianoSlot])
    #expect(ready.preparedSampleBytes == 1_600)
    for (key, v): (UInt8, UInt8) in [(0, 1), (0, 2), (53, 72), (54, 71), (54, 72), (60, 91), (60, 92),
                                     (60, 96), (64, 64), (65, 95), (68, 96), (69, 96), (127, 126), (127, 127)] {
        let reference = donor.hasRegion(at: pianoSlot, key: key, velocity: v) ? donor : base
        #expect(try sound(ready, pianoSlot, key, v) == sound(reference, pianoSlot, key, v))
    }
}

@Test func overlayKeyMasksSpanMultipleGroupsAndKeepGapsInTheDonor() throws {
    let base = try Fixture.bank()
    let patches = try SoundFontImport.parseList("0:0,0:0=7:12")
    let drum = SoundFontAddress(bank: 7, program: 12)
    let donor = try donorBank([layer(44, 44, 42, 117), layer(45, 45, 42, 117, 1)])
    let keys = (UInt8(0)...127).map { SoundFontKeyMapping(source: 44 + ($0 & 1), destination: $0) }
    let result = try base.overlaying(presets: patches, from: donor, keys: keys, maximumSampleBytes: 800)
    #expect(result.decodedSampleBytes == 800)
    #expect(try result.requiredSampleBytes(for: [drum, pianoSlot]) == 1_200)
    let ready = try result.preparing([pianoSlot, drum])
    var mismatches = 0
    for k in UInt8(0)...127 {
        for v in UInt8(1)...127 {
            if ready.hasRegion(at: drum, key: k, velocity: v) != (42...117).contains(v) ||
                !ready.hasRegion(at: pianoSlot, key: k, velocity: v) { mismatches += 1 }
        }
    }
    #expect(mismatches == 0)
    for k: UInt8 in [0, 1, 31, 32, 62, 63, 64, 65, 126, 127] {
        let expected = try sound(donor, pianoSlot, keys[Int(k)].source)
        #expect(try sound(ready, pianoSlot, k) == expected)
        #expect(try sound(ready, drum, k) == expected)
        #expect(try sound(ready, pianoSlot, k, 118) == sound(base, pianoSlot, k, 118))
        #expect(try peak(sound(ready, drum, k, 118)) == 0)
    }
}

@Test func overlaySharesMappedSamplesAndOnlyChargesSelectedKeys() throws {
    let prepared = try Fixture.bank().preparing([pianoSlot])
    let donor = try donorBank([layer(40, 50), layer(60, 80, 1, 127, 1)]).preparing([pianoSlot])
    let assignments = try SoundFontImport.parseList("0:0,0:0=128:0,0:0=128:25")
    let keys = try SoundFontKeyMapping.parseList("48=36,48=35,48")
    #expect(throws: NeiroError.self) {
        try prepared.overlaying(presets: assignments, from: donor, keys: keys, maximumSampleBytes: 799)
    }
    let bank = try prepared.overlaying(presets: assignments, from: donor, keys: keys, maximumSampleBytes: 800)
    #expect(bank.preparedSampleBytes == 800)
    #expect(try bank.requiredSampleBytes(for: [drumSlot]) == 400)
    #expect(try bank.requiredSampleBytes(for: [pianoSlot, drumSlot]) == 800)
    let again = try bank.overlaying(presets: assignments, from: bank, keys: keys)
    #expect(again.decodedSampleBytes == 1_200)
    #expect(try again.preparing([pianoSlot, drumSlot]).decodedSampleBytes == 800)
    for key: UInt8 in [35, 36, 48] {
        #expect(try sound(again, drumSlot, key) == sound(donor, pianoSlot, 48))
    }
    #expect(!bank.hasRegion(at: drumSlot, key: 39))
    #expect(bank.hasRegion(at: pianoSlot, key: 39))
}

@Test func overlayKeepsForcedKeysAndRoutesAcrossRepeatedMoves() throws {
    let base = try Fixture.bank()
    let routes = [[0x0003, 48, 200, 0, 0], [0x0081, 48, 123, 0, 0]]
    let forced = Fixture.Zone(generators: Fixture.base + [(46, 83), (53, 1)], modulators: routes)
    let donor = try donorBank([forced])
    let slots = try SoundFontImport.parseList("0:0")
    let first = try base.overlaying(presets: slots, from: donor, keys: SoundFontKeyMapping.parseList("69=35"))
    let second = try base.overlaying(presets: slots, from: first, keys: SoundFontKeyMapping.parseList("35=97"))
    let a = try Synthesizer(soundFont: donor)
    let b = try Synthesizer(soundFont: second.preparing([pianoSlot]))
    a.send([0x90, 69, 101])
    b.send([0x90, 97, 101])
    for value: UInt8 in [0, 37, 108] {
        a.send([0xb0, 1, value])
        b.send([0xb0, 1, value])
        let expected = a.render(frames: 401)
        #expect(peak(expected) > 0)
        #expect(b.render(frames: 401) == expected)
    }
}

@Test func overlayOutlivesTheDonorAndPreservesTheLiveNoteTarget() throws {
    let base = try Fixture.bank()
    let patches = try SoundFontImport.parseList("0:0=128:0")
    let bytes = Fixture.sf2(depth: 24, cycles: 3, patches: [Fixture.piano], zones: [layer(48, 48, 50)])
    weak var released: SoundFont?
    let bank = try Fixture.withFile(bytes) { url in
        let donor = try SoundFont(url: url)
        released = donor
        return try base.overlaying(presets: patches, from: donor, keys: SoundFontKeyMapping.parseList("48=36"))
    }
    #expect(released == nil)
    let events: [MIDIFile.Event] = [[0x99, 36, 40], [0x99, 36, 99], [0x99, 38, 91]].map {
        .init(time: 0, bytes: $0, port: 0)
    }
    let file = try MIDIFile(events: events, duration: 0.1)
    let subset = try bank.preparing(for: file, maximumSampleBytes: 800)
    let synth = try Synthesizer(soundFont: bank)
    let live = try LiveInstrument(prepared: subset, sampleRate: 48_000)
    for event in events {
        let target = try #require(synth.noteTarget(key: event.bytes[1], velocity: event.bytes[2], channel: 9))
        #expect(target.preset == drumSlot && target.key == event.bytes[1])
        synth.send(event.bytes)
        #expect(live.sendChannelMessages(event.bytes))
    }
    for size in [1, 7, 63, 64, 127, 512, 2_049] {
        var block = [Float](repeating: .nan, count: 2 * size)
        block.withUnsafeMutableBufferPointer { live.render(into: $0) }
        #expect(block == synth.render(frames: size))
        if size > 63 { #expect(peak(block) > 0) }
    }
    #expect(live.overruns == 0)
}

@Test func overlayKeyListValidatesEntriesBeforeUse() throws {
    let keys = try SoundFontKeyMapping.parseList(" 0=127,127=0, 42 , 0 = 127, 0=10 ")
    #expect(keys.map(\.source) == [0, 127, 42, 0])
    #expect(keys.map(\.destination) == [127, 0, 42, 10])
    let encoded = try JSONEncoder().encode(keys)
    #expect(try JSONDecoder().decode([SoundFontKeyMapping].self, from: encoded) == keys)
    for bad in ["", " ", "1=", "2,", ",4", "-1", "+3", "1=2=3", "=4", "128=1", "1=128", "3=4,4",
                "1.0", "1=2,3=2", String(repeating: "1,", count: 128) + "1"] {
        #expect(throws: NeiroError.self) { try SoundFontKeyMapping.parseList(bad) }
    }
}

@Test func overlayRejectsHolesAndConflictsWithoutChangingTheBase() throws {
    let base = try Fixture.bank()
    let donor = try donorBank([layer(48, 56)])
    let assignments = try SoundFontImport.parseList("0:0")
    let key = SoundFontKeyMapping(source: 48, destination: 36)
    let old = try sound(base, pianoSlot, 36)
    let invalid: [[SoundFontKeyMapping]] = [
        [], [.init(source: 128, destination: 0)], [.init(source: 48, destination: 128)],
        [key, .init(source: 49, destination: 36)], [key, .init(source: 47, destination: 35)],
        Array(repeating: key, count: 129)
    ]
    for keys in invalid {
        #expect(throws: NeiroError.self) { try base.overlaying(presets: assignments, from: donor, keys: keys) }
    }
    for bad in [[], [.init(source: drumSlot, destination: pianoSlot)],
                assignments + [.init(source: drumSlot, destination: pianoSlot)]] {
        #expect(throws: NeiroError.self) { try base.overlaying(presets: bad, from: donor) }
    }
    for limit in [0, -1, 399] {
        #expect(throws: NeiroError.self) {
            try base.overlaying(presets: assignments, from: donor, maximumSampleBytes: limit)
        }
    }
    let once = try base.overlaying(presets: assignments + assignments, from: donor, keys: [key, key])
    #expect(try sound(once, pianoSlot, 36) == sound(donor, pianoSlot, 48))
    #expect(try sound(base, pianoSlot, 36) == old)
}

@Test func overlayCValidatesPointersAndKeepsBothSamplePoolsAlive() throws {
    func make() throws -> OpaquePointer {
        let a = try #require(Fixture.sf2().withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
        defer { neiro_bank_free(a) }
        let data = Fixture.sf2(cycles: 3, zones: [layer(48, 48)])
        let b = try #require(data.withUnsafeBytes { neiro_bank_open_memory($0.baseAddress, $0.count, nil) })
        defer { neiro_bank_free(b) }
        var info = NeiroErrorInfo()
        let slot = NeiroPresetAddress(bank: 0, program: 0)
        var p = NeiroPresetImport(source: slot, destination: slot)
        var k = NeiroKeyMapping(source: 48, destination: 36)
        #expect(neiro_bank_overlay_presets(nil, b, &p, 1, &k, 1, 400, &info) == nil)
        #expect(neiro_bank_overlay_presets(a, b, nil, 1, &k, 1, 400, &info) == nil)
        #expect(neiro_bank_overlay_presets(a, b, &p, 1, nil, 1, 400, &info) == nil)
        #expect(neiro_bank_overlay_presets(a, b, &p, 1, &k, 0, 400, &info) == nil)
        #expect(neiro_bank_overlay_presets(a, b, &p, 1, &k, 129, 400, &info) == nil)
        #expect(info.code == NEIRO_ERROR_ARGUMENT)
        #expect(neiro_bank_overlay_presets(a, b, &p, 1, nil, 0, 399, &info) == nil)
        #expect(info.code == NEIRO_ERROR_OUT_OF_MEMORY)
        let c = try #require(neiro_bank_overlay_presets(a, b, &p, 1, &k, 1, 400, &info))
        defer { neiro_bank_free(c) }
        #expect(info.code == NEIRO_OK)
        #expect(neiro_bank_decoded_bytes(c) == 400)
        return try #require(neiro_synth_create(c, 48_000, 16))
    }
    let synth = try make()
    defer { neiro_synth_free(synth) }
    for key: UInt8 in [36, 48] {
        neiro_synth_reset(synth)
        neiro_synth_send(synth, [0x90, key, 100], 3)
        var actual = [Float](repeating: .nan, count: 1_920)
        neiro_synth_render(synth, &actual, 960)
        let ref = try Fixture.bank(Fixture.sf2(cycles: key == 36 ? 3 : 1))
        #expect(try sound(ref, pianoSlot, 48) == actual)
    }
}
