// SPDX-License-Identifier: MIT
import Foundation

/// A time-ordered MIDI stream. Times are relative to the start of the song.
public struct MIDIFile: Sendable {
    public struct Event: Sendable, Equatable {
        public let time: TimeInterval
        public let bytes: [UInt8]
        /// SMF MIDI Port (FF 21) in effect on this track, or zero when absent.
        public let port: UInt8

        public init(time: TimeInterval, bytes: [UInt8]) {
            self.init(time: time, bytes: bytes, port: 0)
        }

        public init(time: TimeInterval, bytes: [UInt8], port: UInt8) {
            self.port = port
            self.time = time
            self.bytes = bytes
        }
    }

    public let events: [Event]
    public let duration: TimeInterval

    // The preset scan and the renderer must interpret SMF port labels alike.
    func outputPorts() throws -> [UInt8: MIDIPort] {
        let ids = Set(events.lazy.map(\.port)).sorted()
        guard ids.count <= 2 else { throw NeiroError.invalidMIDI("At most two MIDI ports are supported.") }
        if ids == [1] { return [1: .b] }
        return Dictionary(uniqueKeysWithValues: zip(ids, [MIDIPort.a, .b]))
    }

    /// Creates a sequence directly, for example to audition an instrument.
    public init(events: [Event], duration: TimeInterval) throws {
        guard duration.isFinite, duration >= 0 else { throw NeiroError.invalidMIDI("Invalid duration.") }
        var last = 0.0
        for event in events {
            guard event.time >= last, event.time <= duration else {
                throw NeiroError.invalidMIDI("Events must be ordered and inside the sequence.")
            }
            last = event.time
        }
        self.duration = duration
        self.events = events
    }

    public init(contentsOf url: URL) throws {
        guard url.isFileURL else { throw NeiroError.invalidMIDI("Choose a local MIDI file.") }
        self = try FileAccess(url).read { try MIDIFile(data: Data(contentsOf: $0, options: .mappedIfSafe)) }
    }

    /// Parses Standard MIDI Files of format 0 or 1, with PPQ or SMPTE division.
    public init(data: Data) throws {
        var file = Reader(data)
        guard try file.integer(4) == 0x4d546864 else { throw NeiroError.invalidMIDI("Missing MThd.") }
        var header = try file.chunk()
        let format = try header.integer(2)
        let count = try header.integer(2)
        let division = try header.integer(2)
        guard format == 0 || format == 1, count > 0, format != 0 || count == 1 else {
            throw NeiroError.invalidMIDI("Expected format 0 with one track or format 1.")
        }
        let clock = try Clock(division)
        var raw = [TickEvent]()
        var end: UInt64 = 0
        var tracks = 0
        while tracks < count {
            let id = try file.integer(4)
            var track = try file.chunk()
            guard id == 0x4d54726b else { continue } // Unknown chunks have the same length prefix.
            let lastTick = try track.events(into: &raw, number: tracks + 1, fileStart: data.startIndex)
            end = max(end, lastTick)
            tracks += 1
        }
        // Stable sort preserves track order and event order at simultaneous ticks.
        if tracks > 1 { raw.sort { $0.tick < $1.tick } }
        var tempo = 500_000
        var anchorTick: UInt64 = 0
        var anchorTime = 0.0
        var events = [Event]()
        events.reserveCapacity(raw.count)
        for e in raw {
            let time = anchorTime + clock.seconds(e.tick - anchorTick, tempo)
            if let us = e.tempo {
                anchorTime = time
                anchorTick = e.tick
                tempo = us
            } else {
                events.append(Event(time: time, bytes: e.bytes, port: e.port))
            }
        }
        self.events = events
        duration = anchorTime + clock.seconds(end - anchorTick, tempo)
    }
}

private struct Clock {
    let ppq: Int
    let ticksPerSecond: Double

    init(_ division: Int) throws {
        if division & 0x8000 == 0 {
            guard division > 0 else { throw NeiroError.invalidMIDI("Zero time division.") }
            ppq = division
            ticksPerSecond = 0
        } else {
            let frames = 256 - (division >> 8), ticks = division & 255
            guard [24, 25, 29, 30].contains(frames), ticks != 0 else {
                throw NeiroError.invalidMIDI("Invalid SMPTE time division.")
            }
            ppq = 0
            let fps = frames == 29 ? 30_000.0 / 1001 : Double(frames)
            ticksPerSecond = fps * Double(ticks)
        }
    }

    func seconds(_ ticks: UInt64, _ tempo: Int) -> Double {
        if ppq == 0 { return Double(ticks) / ticksPerSecond }
        return Double(ticks) * Double(tempo) / (1_000_000 * Double(ppq))
    }
}

private struct TickEvent {
    let tick: UInt64
    var tempo: Int?
    var bytes: [UInt8] = []
    var port: UInt8 = 0
}

private struct Reader {
    let data: Data
    var cursor: Int

    init(_ data: Data) {
        self.data = data
        cursor = data.startIndex
    }

    mutating func byte() throws -> UInt8 {
        guard cursor < data.endIndex else { throw NeiroError.invalidMIDI("Unexpected end of data.") }
        defer { cursor += 1 }
        return data[cursor]
    }

    mutating func take(_ count: Int) throws -> Data {
        guard count <= data.endIndex - cursor else { throw NeiroError.invalidMIDI("Truncated event or chunk.") }
        defer { cursor += count }
        return data[cursor..<(cursor + count)]
    }

    mutating func integer(_ count: Int) throws -> Int {
        var value = 0
        for _ in 0..<count { value = (value << 8) | Int(try byte()) }
        return value
    }

    mutating func chunk() throws -> Reader {
        let length = try integer(4)
        return Reader(try take(length))
    }

    mutating func variable() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let octet = try byte()
            value = (value << 7) | Int(octet & 127)
            if octet < 128 { return value }
        }
        throw NeiroError.invalidMIDI("Variable-length quantity exceeds four bytes.")
    }

    mutating func events(into out: inout [TickEvent], number: Int, fileStart: Int) throws -> UInt64 {
        var tick: UInt64 = 0
        // Report offsets relative to the supplied SMF, even for a slice
        // of a larger Data buffer. A status byte inside an event is not
        // a safe place to resynchronize a stream with running status.
        func unexpected(_ value: UInt8, _ index: Int, _ reason: String) -> NeiroError {
            let hex = String(format: "0x%02X", value)
            return .invalidMIDI("\(reason) \(hex) at track \(number), tick \(tick), byte offset \(index - fileStart).")
        }

        var running: UInt8?
        var port: UInt8 = 0
        while cursor < data.endIndex {
            let (sum, overflow) = tick.addingReportingOverflow(UInt64(try variable()))
            guard !overflow else { throw NeiroError.invalidMIDI("Time overflow.") }
            tick = sum
            var status = try byte()
            if status < 128 {
                guard let running else { throw unexpected(status, cursor - 1, "Missing running status before") }
                status = running
                cursor -= 1
            }
            running = status < 0xf0 ? status : nil
            switch status {
            case 0xff:
                let type = try byte()
                let length = try variable()
                if type == 0x2f {
                    guard length == 0 else { throw NeiroError.invalidMIDI("Invalid End of Track.") }
                    return tick
                } else if type == 0x21 {
                    guard length == 1 else { throw NeiroError.invalidMIDI("Invalid MIDI port length.") }
                    port = try byte()
                } else if type == 0x51 {
                    guard length == 3 else { throw NeiroError.invalidMIDI("Invalid tempo length.") }
                    let tempo = try integer(3)
                    guard tempo > 0 else { throw NeiroError.invalidMIDI("Invalid tempo.") }
                    out.append(TickEvent(tick: tick, tempo: tempo))
                } else {
                    _ = try take(length)
                }
            case 0xf0, 0xf7:
                let length = try variable()
                let contents = try take(length)
                // F7 is the SMF continuation/escape marker. Only the payload
                // goes onto the MIDI wire, including its final F7 if present.
                var bytes: [UInt8] = status == 0xf0 ? [status] : []
                bytes.append(contentsOf: contents)
                out.append(TickEvent(tick: tick, bytes: bytes, port: port))
            case 0x80...0xef:
                let n = (status & 0xe0) == 0xc0 ? 1 : 2
                var bytes = [status]
                for _ in 0..<n {
                    let value = try byte()
                    guard value < 128 else { throw unexpected(value, cursor - 1, "Invalid channel data byte") }
                    bytes.append(value)
                }
                out.append(TickEvent(tick: tick, bytes: bytes, port: port))
            default: throw unexpected(status, cursor - 1, "Unsupported event status")
            }
        }
        return tick
    }
}
