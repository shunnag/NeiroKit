// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

@Test func midiPortsKeepIndependentRunningStatusAndSysEx() throws {
    let s = try Fixture.synth()
    s.send([0x90, 69])
    s.send([0xc0, 1, 0x90, 69, 127], port: .b)
    s.send(127, port: .a)
    #expect(s.activeVoices == 2)
    #expect(s.selection()?.target?.program == 0)
    #expect(s.selection(port: .b)?.target?.program == 1)
    s.send([69, 0], port: .b)
    _ = s.render(frames: 1000)
    #expect(s.activeVoices == 1)
    #expect(abs(frequency(s.render(frames: 4400)) - 440) < 1)
    s.send(Array(Wire.gsReset.prefix(5)), port: .b)
    s.send([70, 127])
    #expect(s.activeVoices == 2)
    s.send(Array(Wire.gsReset.dropFirst(5)), port: .b)
    #expect(s.activeVoices == 0)
    s.send(Wire.gs([0x50, 0x11, 0, 0, 1]))
    #expect(s.selection(port: .b)?.target?.program == 1)
    #expect(s.selection()?.target?.program == 0)
    s.send(Wire.gs([0x50, 0x11, 0, 0, 1]), port: .b)
    #expect(s.selection()?.target?.program == 1)
}

@Test func gsDualModulesResetAndMixIndependently() throws {
    let s = try Fixture.synth()
    s.send(Wire.gs([0, 0, 127, 1]))
    s.send([0x90, 69, 127])
    s.send([0xc0, 1, 0x90, 69, 127], port: .b)
    _ = s.render(frames: 256)
    s.send(Wire.gsReset)
    #expect(s.activeVoices == 1)
    #expect(s.selection(port: .b)?.target?.program == 1)
    #expect(abs(frequency(s.render(frames: 4400)) - 880) < 2)
    s.send(Wire.gs([0x40, 0, 4, 0]), port: .b)
    #expect(peak(s.render(frames: 512)) == 0)
    s.send([0x90, 69, 120])
    #expect(peak(s.render(frames: 512)) > 0.01)
    s.send(Wire.gs([0, 0, 127, 0]))
    #expect(s.activeVoices == 0)
    s.send(Wire.gs([0, 1, 1, 1])) // Input of part A1 is port B.
    s.send([0x90, 69, 127])
    #expect(s.activeVoices == 0)
    s.send([0x90, 69, 127], port: .b)
    #expect(s.activeVoices == 2)
}

@Test func midiPortMetaIsTrackLocalAndRewindsBothParts() throws {
    let a: [UInt8] = [0, 0xff, 0x21, 1, 1, 0, 0xc0, 1, 0, 0x90, 69, 127, 0x83, 0x60, 0xff, 0x2f, 0]
    let b: [UInt8] = [0, 0xc0, 0, 0, 0x90, 69, 127, 0x83, 0x60, 0xff, 0x2f, 0]
    let song = try MIDIFile(data: Fixture.midi([a, b]))
    #expect(song.events.map(\.port) == [1, 1, 0, 0])
    let r = try MIDIRenderer(file: song, soundFont: Fixture.bank(), sampleRate: 44000, tail: 0)
    var pcm = [Float](repeating: 0, count: 4400)
    _ = pcm.withUnsafeMutableBufferPointer { r.render(into: $0) }
    #expect(r.synthesizer.activeVoices == 2)
    #expect(r.synthesizer.selection(port: .b)?.target?.program == 1)
    #expect(r.synthesizer.selection()?.target?.program == 0)
    let s = try Fixture.synth()
    for e in song.events { s.send(e.bytes, port: e.port == 1 ? .b : .a) }
    #expect(pcm == s.render(frames: 2200))
    r.rewind()
    var other = pcm
    _ = other.withUnsafeMutableBufferPointer { r.render(into: $0) }
    #expect(pcm == other)
    let extra = try MIDIFile(events: (0...2).map { .init(time: 0, bytes: [0xc0, 0], port: $0) }, duration: 1)
    #expect(throws: NeiroError.self) { try MIDIRenderer(file: extra, soundFont: Fixture.bank()) }
    #expect(throws: NeiroError.self) { try MIDIFile(data: Fixture.midi([[0, 0xff, 0x21, 2, 0, 1]])) }
}

@Test func gsDelayAndXGVariationReachOnlyTheirEnabledBuses() throws {
    let burst = Fixture.sf2(zones: [.init(generators: [(33, -32768), (34, -32768), (53, 0)])])
    let s = try Fixture.synth(burst)
    let note: [UInt8] = [0xb0, 91, 0, 94, 127, 0x90, 69, 127]
    func tail(_ setup: [UInt8]) -> Float {
        s.send(setup + note)
        #expect(peak(s.render(frames: 100)) > 0.01)
        return peak(s.render(frames: 20000))
    }
    #expect(tail(Wire.gsReset) > 0.01)
    #expect(tail(Wire.gsReset + Wire.gs([0x40, 1, 0x58, 0])) == 0)
    #expect(tail(Wire.gs([0, 0, 0x7f, 1])) == 0)
    #expect(tail(Wire.xgOn) == 0)
    let system = Wire.xgOn + Wire.xg([2, 1, 0x5a, 1])
    #expect(tail(system) > 0.01)
    #expect(tail(system + Wire.xg([2, 1, 0x56, 0])) == 0)
    #expect(tail(system + Wire.xg([2, 1, 0x40, 0, 0])) == 0)
    s.send(Wire.gsReset + Wire.gs([0x40, 1, 0x52, 45]) + note) // 10 ms
    _ = s.render(frames: 101)
    #expect(peak(s.render(frames: 338)) == 0)
    #expect(peak(s.render(frames: 100)) > 0.01)
    s.reset()
    #expect(peak(s.render(frames: 20000)) == 0)
}

@Test func splitSysExKeepsItsPortAndCustomMappingsSurviveRewind() throws {
    // The two chunks of a GS DT1 on B straddle a program change on A.
    let dt = Wire.gs([0x40, 0x11, 0, 8, 3])
    let a: [UInt8] = [1, 0xc0, 1, 0x83, 0x5f, 0xff, 0x2f, 0]
    var b: [UInt8] = [0, 0xff, 0x21, 1, 1, 0, 0xf0, 4]
    b += dt[1...4]
    b += [2, 0xf7, UInt8(dt.count - 5)]
    b += dt.dropFirst(5)
    b += [0, 0x90, 69, 127, 0x83, 0x5e, 0xff, 0x2f, 0]
    let song = try MIDIFile(data: Fixture.midi([b, a]))
    #expect(song.events.map(\.port) == [1, 0, 1, 1])
    let config = MIDIConfiguration(profile: .sc88, mappings: [
        .init(map: .sc88, variation: 8, program: 3, target: .init(bank: 0, program: 1))
    ])
    let r = try MIDIRenderer(file: song, soundFont: Wire.combined(), sampleRate: 44000,
                             tail: 0, configuration: config)
    func read() -> [Float] {
        var samples = [Float](repeating: 0, count: 8800)
        _ = samples.withUnsafeMutableBufferPointer { r.render(into: $0) }
        return samples
    }
    let block = read()
    #expect(peak(block) > 0.01)
    #expect(r.synthesizer.selection(port: .b)?.resolution == .rule)
    #expect(r.synthesizer.selection(port: .b)?.target?.program == 1)
    #expect(r.synthesizer.selection()?.resolution == .exact)
    r.rewind()
    #expect(r.synthesizer.selection(port: .b)?.target?.program == 0)
    #expect(block.elementsEqual(read()))
}

@Test func nonstandardPortLabelsPreserveTwoDistinctParts() throws {
    for (ids, expected): ([UInt8], [UInt8: MIDIPort]) in [
        ([1], [1: .b]), ([4], [4: .a]), ([3, 2], [2: .a, 3: .b]), ([0, 4], [0: .a, 4: .b])
    ] {
        let song = try MIDIFile(events: ids.map { .init(time: 0, bytes: [0xc0, 1], port: $0) }, duration: 0.1)
        let r = try MIDIRenderer(file: song, soundFont: Fixture.bank())
        #expect(r.ports == expected)
    }
}

@Test func fanOutRebuildsAcrossMuteReassignmentResetAndRestore() throws {
    let s = try Fixture.synth(polyphony: 64)
    s.send(Wire.xgOn)
    for part in UInt8(0)...31 { s.send(Wire.xg([8, part, 4, 31])) }
    let all = try s.snapshot()
    s.send([0x90, 69, 100])
    #expect(s.activeVoices == 0)
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 32)
    s.send([0xbf, 120, 0], port: .b)
    #expect(s.activeVoices == 0)
    s.send(Wire.xg([8, 31, 4, 127]) + Wire.xg([8, 0, 4, 0]))
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 30)
    s.send([0x90, 69, 100])
    #expect(s.activeVoices == 31)
    let split = try s.snapshot()
    s.reset()
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 1)
    try s.restore(all)
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 32)
    try s.restore(split)
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 30)
    s.send(Wire.gsReset)
    s.send([0x9f, 69, 100], port: .b)
    #expect(s.activeVoices == 1)
}
