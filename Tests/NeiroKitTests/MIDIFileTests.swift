// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

extension Fixture {
    static func midi(_ tracks: [[UInt8]], division: UInt16 = 480, format: UInt16? = nil) -> Data {
        var d = Data("MThd".utf8)
        d.append(contentsOf: [0, 0, 0, 6])
        d.le((format ?? (tracks.count == 1 ? 0 : 1)).bigEndian)
        d.le(UInt16(tracks.count).bigEndian)
        d.le(division.bigEndian)
        for t in tracks {
            d.append(contentsOf: "MTrk".utf8)
            d.le(UInt32(t.count).bigEndian)
            d.append(contentsOf: t)
        }
        return d
    }

    static var song: Data {
        midi([
            [0, 0xff, 3, 2, 65, 66, 0, 0xff, 0x51, 3, 0x07, 0xa1, 0x20,
             0x83, 0x60, 0xff, 0x51, 3, 0x0f, 0x42, 0x40, 0, 0xff, 0x2f, 0],
            [0, 0xc0, 1, 0x81, 0x70, 0x90, 69, 127, 0x81, 0x70, 69, 0,
             0, 0xc0, 0, 0, 0x90, 69, 127, 0x83, 0x60, 0x80, 69, 0, 0x81, 0x70, 0xff, 0x2f, 0],
        ])
    }
}

@Test func formatOneMergesTempoTracksAndRunningStatus() throws {
    let song = try MIDIFile(data: Fixture.song)
    #expect(song.duration == 2)
    #expect(song.events.map(\.time) == [0, 0.25, 0.5, 0.5, 0.5, 1.5])
    #expect(song.events[2].bytes == [0x90, 69, 0])
    let sliced = (Data([9, 2, 1]) + Fixture.song).dropFirst(3)
    #expect(try MIDIFile(data: sliced).events == song.events)
}

@Test func formatZeroSMPTEAndSplitSysEx() throws {
    let track: [UInt8] = [
        0, 0xf0, 3, 0x7e, 0x7f, 9, 0, 0xf7, 2, 1, 0xf7, 0, 0xff, 0x51, 3, 1, 2, 3,
        0x87, 0x68, 0x90, 69, 100, 0, 0xff, 0x2f, 0,
    ]
    let song = try MIDIFile(data: Fixture.midi([track], division: 0xe728)) // 25 fps, 40 ticks/frame
    #expect(song.duration == 1)
    #expect(song.events[0].bytes == [0xf0, 0x7e, 0x7f, 9])
    #expect(song.events[1].bytes == [1, 0xf7])
    let drop = try MIDIFile(data: Fixture.midi([track], division: 0xe328))
    #expect(abs(drop.duration - 1001.0 / 1200) < 1e-9)
}

@Test func noDriftAcrossFractionalTickBoundaries() throws {
    var track: [UInt8] = [0, 0x90, 69, 127]
    for _ in 0..<9600 { track.append(contentsOf: [1, 69, 0]) }
    track.append(contentsOf: [0, 0xff, 0x2f, 0])
    let song = try MIDIFile(data: Fixture.midi([track], division: 960))
    #expect(song.duration == 5)
    #expect(song.events.last?.time == 5)
}

@Test func invalidMIDIIsRejected() throws {
    let malformed: [Data] = [
        Data(), Fixture.song.dropLast(), Fixture.midi([], division: 480),
        Fixture.midi([[0, 0x91]]), Fixture.midi([[0, 0x91, 0x80, 0]]),
        Fixture.midi([[0, 0xff, 0x51, 3, 0, 0, 0]]), Fixture.midi([[0, 0xff, 3, 12, 0]]),
        Fixture.midi([[0, 62, 64]]), Fixture.midi([[0, 0xf0, 10, 1]]),
        Fixture.midi([[0, 0x90, 10, 20, 0, 0xff, 1, 0, 0, 10, 20]]),
        Fixture.midi([[0xff, 0xff, 0xff, 0xff, 4, 0x90, 69, 127]]),
        Fixture.midi([[]], division: 0), Fixture.midi([[]], division: 0xfe05),
        Fixture.midi([[]], format: 2), Fixture.midi([[], []], format: 0),
    ]
    for d in malformed { #expect(throws: NeiroError.self) { try MIDIFile(data: d) } }
    #expect(throws: NeiroError.self) { try MIDIFile(events: [.init(time: -1, bytes: [])], duration: 1) }
    #expect(throws: NeiroError.self) { try MIDIFile(events: [], duration: .infinity) }
}

@Test func rendererPlacesEventsExactlyAndRewinds() throws {
    let r = try MIDIRenderer(file: MIDIFile(data: Fixture.song), soundFont: Fixture.bank(),
                             sampleRate: 44000, tail: 0.25)
    #expect(r.totalFrames == 99000)
    var samples = [Float](repeating: -1, count: 2 * r.totalFrames + 4)
    let frames = samples.withUnsafeMutableBufferPointer { r.render(into: $0) }
    #expect(r.isFinished && frames == 99000)
    #expect(samples.prefix(22000).allSatisfy { $0 == 0 })
    #expect(samples[22002] != 0)
    #expect(abs(frequency(Array(samples[22000..<44000])) - 880) < 1)
    #expect(abs(frequency(Array(samples[48000..<128000])) - 440) < 1)
    #expect(samples.suffix(44000).allSatisfy { $0 == 0 })
    r.rewind()
    var chunk = [Float](repeating: 0, count: 514)
    var small = [Float]()
    while !r.isFinished {
        let n = chunk.withUnsafeMutableBufferPointer { r.render(into: $0) }
        small.append(contentsOf: chunk.prefix(n * 2))
    }
    #expect(small.elementsEqual(samples.prefix(2 * frames)))
}

@Test func danglingPedalIsReleasedAtEnd() throws {
    let file = try MIDIFile(events: [.init(time: 0, bytes: [0xb0, 64, 127, 0x90, 69, 127])], duration: 0.1)
    let r = try MIDIRenderer(file: file, soundFont: Fixture.bank(), sampleRate: 44000, tail: 0.05)
    var pcm = [Float](repeating: 0, count: 13200)
    pcm.withUnsafeMutableBufferPointer { _ = r.render(into: $0) }
    #expect(peak(pcm) > 0.1)
    #expect(pcm.suffix(1000).allSatisfy { $0 == 0 })
    #expect(r.synthesizer.activeVoices == 0)
}

@Test func waveOutputIsBoundedAndNeverOverwrites() async throws {
    let r = try MIDIRenderer(file: MIDIFile(data: Fixture.song), soundFont: Fixture.bank(),
                             sampleRate: 44100, tail: 0.25)
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: directory) }
    let url = directory.appendingPathComponent("song.wav")
    try r.writeWave(to: url)
    let bytes = try Data(contentsOf: url)
    #expect(bytes.count == 44 + r.totalFrames * 4)
    #expect(bytes.prefix(4) == Data("RIFF".utf8))
    #expect(bytes[8..<12] == Data("WAVE".utf8))
    #expect(bytes[36..<40] == Data("data".utf8))
    #expect(bytes.suffix(300).allSatisfy { $0 == 0 })
    #expect(r.isFinished)
    r.rewind()
    let start = r.advance(frames: 73)
    #expect(throws: CocoaError.self) { try r.writeWave(to: url) }
    #expect(r.position == start)
    #expect(try Data(contentsOf: url) == bytes)
    #if os(macOS)
    let link = directory.appendingPathComponent("dangling.wav")
    let missing = directory.appendingPathComponent("missing.wav")
    try manager.createSymbolicLink(at: link, withDestinationURL: missing)
    #expect(throws: CocoaError.self) { try r.writeWave(to: link) }
    #expect(r.position == start)
    #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == missing.path)
    try manager.removeItem(at: link)
    #endif
    // Even a zero-frame export must respect cancellation before creating a file.
    let cancelled = Task {
        let empty = try MIDIFile(events: [], duration: 0)
        let renderer = try MIDIRenderer(file: empty, soundFont: Fixture.bank(), tail: 0)
        withUnsafeCurrentTask { $0?.cancel() }
        try renderer.writeWave(to: directory.appendingPathComponent("cancelled.wav"))
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["song.wav"])
}

@Test func channelErrorsReportTheOffendingByteWithinTheSMF() throws {
    let end: [UInt8] = [0, 0xff, 0x2f, 0]
    // Two track chunks. The second begins at offset 34. A control byte
    // cannot serve as either data byte of a channel message.
    let cases: [([UInt8], String)] = [
        ([3, 0x80, 0x9a, 111], "Invalid channel data byte 0x9A at track 2, tick 3, byte offset 36."),
        ([1, 0x90, 48, 90, 0x81, 0, 48, 0xf7], "Invalid channel data byte 0xF7 at track 2, tick 129, byte offset 41."),
        ([0, 61, 127], "Missing running status before 0x3D at track 2, tick 0, byte offset 35."),
        ([0, 0xf9], "Unsupported event status 0xF9 at track 2, tick 0, byte offset 35.")
    ]
    for (track, expected) in cases {
        let file = Fixture.midi([end, track + end])
        for input in [file, (Data([44, 55, 66]) + file).dropFirst(3)] {
            do {
                _ = try MIDIFile(data: input)
                Issue.record("Accepted invalid channel data")
            } catch NeiroError.invalidMIDI(let message) {
                #expect(message == expected)
            }
        }
    }
}
