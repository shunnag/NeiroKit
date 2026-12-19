// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

private extension Bank {
    func decode(_ region: borrowing Region, from start: Int, to output: UnsafeMutablePointer<Float>) {
        let count = region.end - start
        if let pcm = region.pcm {
            output.initialize(from: pcm + (start - region.begin), count: count)
        } else {
            decode(start: start, count: count, into: output)
        }
    }
}

// During a second preparation, two regions can have identical SF2
// offsets but refer to samples from different files. Compare decoded
// ranges by their actual locations, in Float units. A separate tag
// keeps them disjoint from offsets in the sole mapped sample pool.
// These coordinates are never converted back to pointers.
private struct SampleSpan {
    let layer: UnsafeMutablePointer<Region>
    let start, end: UInt

    init(_ layer: UnsafeMutablePointer<Region>) {
        self.layer = layer
        let r = layer.pointee
        if let samples = r.pcm {
            let index = UInt(bitPattern: samples) / UInt(MemoryLayout<Float>.stride)
            start = index | (1 << (UInt.bitWidth - 1))
        } else {
            start = UInt(r.begin)
        }
        end = start + UInt(r.end - r.begin)
    }
}

private extension Storage {
    func copyName(_ name: UnsafePointer<CChar>) throws -> UnsafePointer<CChar> {
        try copy(.init(start: name, count: strlen(name) + 1)).baseAddress!
    }

    func decoded(_ source: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                 limit: UInt) throws -> ([Preset], Int) {
        var indices = Set<Int>()
        for address in selection {
            guard let preset = source.find(Int(address.bank), Int(address.program)) else {
                throw Failure(NEIRO_ERROR_MISSING_PRESET, "Selected preset not found")
            }
            indices.insert(preset - source.presets.baseAddress!)
        }

        // A prepared bank owns every byte it reads during playback. The
        // original file, including a mapping or previous PCM pool, may go away.
        var presets: [Preset] = []
        var ranges: [SampleSpan] = []
        for index in indices.sorted() {
            let preset = source.presets[index]
            let count = preset.regions.count
            let base = try allocate(Region.self, count: count)
            let groups = count < 32 ? nil : try buffer(repeating: UInt64(0), count: ((count + 63) / 64) * 256)
            for i in 0..<count {
                var r = preset.regions[i]
                r.setModulators(try copy(r.modulators))
                (base + i).initialize(to: r)
                ranges.append(SampleSpan(base + i))
                if let groups {
                    let start = (i / 64) * 256
                    let bit = UInt64(1) << (i % 64)
                    for k in r.lowKey...r.highKey { groups[start + k] |= bit }
                    for v in r.lowVelocity...r.highVelocity { groups[start + 128 + v] |= bit }
                }
            }
            var result = Preset(bank: preset.bank, program: preset.program, name: try copyName(preset.name),
                                regions: .init(start: base, count: count))
            if let groups { result.groups = .init(groups) }
            presets.append(result)
        }

        // Charge only the union of sample intervals, even for overlapping
        // layers. Compute the whole cost before committing sample memory.
        ranges.sort { $0.start < $1.start }
        var end: UInt = 0
        var points = 0
        for span in ranges where span.end > end {
            let next = Int(span.end - max(end, span.start))
            guard next <= Int.max / MemoryLayout<Float>.stride - points else { throw Failure.noMemory }
            points += next
            end = span.end
        }
        let bytes = points * MemoryLayout<Float>.stride
        guard UInt(bytes) <= limit else {
            throw Failure(NEIRO_ERROR_OUT_OF_MEMORY, "Selected presets exceed the PCM byte limit")
        }
        let samples = try allocate(Float.self, count: points)
        var filled = 0
        end = 0
        for span in ranges {
            let r = span.layer
            end = max(end, span.start)
            let shared = Int(end - span.start)
            let offset = filled - shared
            if end < span.end {
                source.decode(r.pointee, from: r.pointee.begin + shared, to: samples + filled)
                filled += Int(span.end - end)
                end = span.end
            }
            r.pointee.pcm = UnsafePointer(samples + offset)
        }
        return (presets, bytes)
    }

    func prepare(_ source: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                 limit: UInt) throws -> OpaquePointer {
        let (presets, bytes) = try decoded(source, selection, limit: limit)
        let bank = Bank(storage: .passUnretained(self), name: try copyName(source.name),
                        bitDepth: source.bitDepth, presets: try copy(presets),
                        layout: source.layout, decodedBytes: bytes)
        return try handle(bank)
    }

    // The base stays alive via the storage parent. Only one file needs
    // to remain mapped. All donor layers and samples are independent.
    func importing(into base: Bank, from donor: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                   limit: UInt) throws -> OpaquePointer {
        guard UInt(base.decodedBytes) < limit else { throw Failure.noMemory }
        let available = limit - UInt(base.decodedBytes)
        let (patches, bytes) = try decoded(donor, selection, limit: available)
        guard bytes <= Int.max - base.decodedBytes else { throw Failure.noMemory }
        var entries: [Preset] = []
        entries.reserveCapacity(base.presets.count + patches.count)
        var i = 0
        for patch in patches {
            let key = (patch.bank, patch.program)
            while i < base.presets.count {
                let p = base.presets[i]
                let old = (p.bank, p.program)
                if old > key { break }
                if old < key { entries.append(p) }
                i += 1
            }
            entries.append(patch)
        }
        entries.append(contentsOf: base.presets[i...])
        let table = try copy(entries)
        let bank = Bank(storage: .passUnretained(self), name: base.name,
                        bitDepth: max(base.bitDepth, donor.bitDepth), presets: table,
                        layout: ToneLayout(table), high: base.high, low: base.low,
                        decodedBytes: base.decodedBytes + bytes)
        return try handle(bank)
    }
}

@_cdecl("neiro_bank_prepare")
public func prepareBank(_ source: OpaquePointer?, _ list: UnsafePointer<NeiroPresetAddress>?,
                        _ count: Int, _ limit: Int, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        guard let source else { throw Failure(NEIRO_ERROR_ARGUMENT, "Missing source bank") }
        guard let list, (1...65_536).contains(count), limit != 0 else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Expected 1-65536 presets and a positive PCM byte limit")
        }
        return try Storage().prepare(UnsafePointer<Bank>(source).pointee, .init(start: list, count: count),
                                     limit: UInt(bitPattern: limit))
    }
}

@_cdecl("neiro_bank_import_presets")
public func importPresets(_ base: OpaquePointer?, _ donor: OpaquePointer?,
                          _ list: UnsafePointer<NeiroPresetAddress>?, _ count: Int,
                          _ limit: Int, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        guard let base, let donor, let list, (1...65_536).contains(count), limit != 0 else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Expected two banks, 1-65536 presets and a positive PCM byte limit")
        }
        let original = UnsafePointer<Bank>(base).pointee
        let storage = Storage(parent: original.storage.takeUnretainedValue())
        return try storage.importing(into: original, from: UnsafePointer<Bank>(donor).pointee,
                                     .init(start: list, count: count), limit: UInt(bitPattern: limit))
    }
}

@_cdecl("neiro_bank_decoded_bytes")
public func bankDecodedBytes(_ bank: OpaquePointer?) -> Int {
    guard let bank else { return 0 }
    return UnsafePointer<Bank>(bank).pointee.decodedBytes
}
