// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

private extension Bank {
    func decode(_ region: borrowing Region, from start: Int, to output: UnsafeMutablePointer<Float>) {
        let count = region.length - start
        if let pcm = region.pcm {
            output.initialize(from: pcm + start, count: count)
        } else {
            decode(start: region.poolOffset + start, count: count, into: output)
        }
    }
}

// During a second preparation, two regions can have identical SF2
// offsets but refer to samples from different files. Compare decoded
// ranges by their actual locations, in Float units. A separate tag
// keeps them disjoint from offsets in the sole mapped sample pool.
// These coordinates are never converted back to pointers.
private struct SampleSpan {
    let index: Int
    let start, end: UInt

    init(_ r: borrowing Region, index: Int) {
        self.index = index
        if let samples = r.pcm {
            let index = UInt(bitPattern: samples) / UInt(MemoryLayout<Float>.stride)
            start = index | (1 << (UInt.bitWidth - 1))
        } else {
            start = UInt(r.poolOffset)
        }
        end = start + UInt(r.length)
    }
}

// The host query and the actual decode use the same plan. An oversized
// request can fail before copying regions, group masks or any sample data.
private struct SamplePlan {
    let presets: [Int]
    let ranges: [SampleSpan]
    let points: Int
    var bytes: Int { points * MemoryLayout<Float>.stride }

    init(_ source: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>) throws {
        var indices = Set<Int>()
        for address in selection {
            guard let preset = source.find(Int(address.bank), Int(address.program)) else {
                throw Failure(NEIRO_ERROR_MISSING_PRESET, "Selected preset not found")
            }
            indices.insert(preset - source.presets.baseAddress!)
        }
        presets = indices.sorted()
        var ranges: [SampleSpan] = []
        for index in presets {
            for region in source.presets[index].regions {
                ranges.append(SampleSpan(region, index: ranges.count))
            }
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
        self.points = points
        self.ranges = ranges
    }
}

private struct ImportAddress: Hashable {
    let bank, program: Int

    init(_ address: NeiroPresetAddress) {
        bank = Int(address.bank)
        program = Int(address.program)
    }

    init(_ preset: Preset) {
        bank = preset.bank
        program = preset.program
    }
}

// Decode the unique inputs once, then build lightweight aliases. A kit
// moved to or from bank 128 must be classified at its new address.
private func relocated(_ patches: [Preset], to destinations: [ImportAddress: ImportAddress],
                       budget: inout RegionBudget) throws -> [Preset] {
    let bySource = Dictionary(uniqueKeysWithValues: patches.map { (ImportAddress($0), $0) })
    var sorted: [Preset] = []
    sorted.reserveCapacity(destinations.count)
    for (target, source) in destinations {
        guard let patch = bySource[source] else {
            throw Failure(NEIRO_ERROR_MISSING_PRESET, "Selected preset not found")
        }
        for r in patch.regions { try budget.add(r) }
        if target == source {
            sorted.append(patch)
        } else {
            var result = Preset(bank: target.bank, program: target.program,
                                name: patch.name, regions: patch.regions)
            result.groups = patch.groups
            sorted.append(result)
        }
    }
    sorted.sort { ($0.bank, $0.program) < ($1.bank, $1.program) }
    return sorted
}

extension Storage {
    func indexedPreset(bank: Int, program: Int, name: UnsafePointer<CChar>,
                       regions: UnsafeBufferPointer<Region>) throws -> Preset {
        var result = Preset(bank: bank, program: program, name: name, regions: regions)
        if regions.count >= 32 {
            let groups = try buffer(repeating: UInt64(0), count: ((regions.count + 63) / 64) * 256)
            for (i, r) in regions.enumerated() {
                let start = (i / 64) * 256
                let bit = UInt64(1) << (i % 64)
                for k in r.lowKey...r.highKey { groups[start + k] |= bit }
                for v in r.lowVelocity...r.highVelocity { groups[start + 128 + v] |= bit }
            }
            result.groups = .init(groups)
        }
        return result
    }
}

private extension Storage {
    func copyName(_ name: UnsafePointer<CChar>) throws -> UnsafePointer<CChar> {
        try copy(.init(start: name, count: strlen(name) + 1)).baseAddress!
    }

    func decoded(_ source: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                 limit: UInt) throws -> ([Preset], Int) {
        let plan = try SamplePlan(source, selection)
        guard UInt(plan.bytes) <= limit else {
            throw Failure(NEIRO_ERROR_OUT_OF_MEMORY, "Selected presets exceed the PCM byte limit")
        }

        // A prepared bank owns every byte it reads during playback. The
        // original file, including a mapping or previous PCM pool, may go away.
        var presets: [Preset] = []
        let layers = try allocate(Region.self, count: plan.ranges.count)
        var next = layers
        for index in plan.presets {
            let preset = source.presets[index]
            let count = preset.regions.count
            let base = next
            next += count
            for i in 0..<count {
                var r = preset.regions[i]
                r.setModulators(try copy(r.modulators))
                (base + i).initialize(to: r)
            }
            presets.append(try indexedPreset(bank: preset.bank, program: preset.program, name: copyName(preset.name),
                                              regions: .init(start: base, count: count)))
        }

        let samples = try allocate(Float.self, count: plan.points)
        var filled = 0
        var end: UInt = 0
        for span in plan.ranges {
            let r = layers + span.index
            end = max(end, span.start)
            let shared = Int(end - span.start)
            let offset = filled - shared
            if end < span.end {
                source.decode(r.pointee, from: shared, to: samples + filled)
                filled += Int(span.end - end)
                end = span.end
            }
            r.pointee.pcm = UnsafePointer(samples + offset)
        }
        return (presets, plan.bytes)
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
                   destinations: [ImportAddress: ImportAddress] = [:], overlay: PresetOverlay? = nil,
                   limit: UInt) throws -> OpaquePointer {
        guard UInt(base.decodedBytes) < limit else { throw Failure.noMemory }
        let available = limit - UInt(base.decodedBytes)
        let (decoded, bytes) = try withExtendedLifetime(Storage()) { scratch in
            let source = try overlay?.projected(donor, selection, using: scratch) ?? donor
            return try self.decoded(source, selection, limit: available)
        }
        var budget = RegionBudget()
        let patches = destinations.isEmpty ? decoded : try relocated(decoded, to: destinations, budget: &budget)
        guard bytes <= Int.max - base.decodedBytes else { throw Failure.noMemory }
        var entries: [Preset] = []
        entries.reserveCapacity(base.presets.count + patches.count)
        var i = 0
        for patch in patches {
            let key = (patch.bank, patch.program)
            while i < base.presets.count && (base.presets[i].bank, base.presets[i].program) < key {
                entries.append(base.presets[i])
                i += 1
            }
            if i < base.presets.count, (base.presets[i].bank, base.presets[i].program) == key {
                let original = base.presets[i]
                i += 1
                if let overlay {
                    entries.append(try overlay.merged(original, patch, in: self, budget: &budget))
                    continue
                }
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

@_cdecl("neiro_bank_required_sample_bytes")
public func requiredSampleBytes(_ source: OpaquePointer?, _ list: UnsafePointer<NeiroPresetAddress>?,
                                _ count: Int, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> Int {
    attempt(info, 0) {
        guard let source, let list, (1...65_536).contains(count) else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Expected a source bank and 1-65536 presets")
        }
        return try SamplePlan(UnsafePointer<Bank>(source).pointee, .init(start: list, count: count)).bytes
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

@_cdecl("neiro_bank_import_mapped_presets")
public func importMappedPresets(_ base: OpaquePointer?, _ donor: OpaquePointer?,
                                _ list: UnsafePointer<NeiroPresetImport>?, _ count: Int,
                                _ limit: Int, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) { try importing(base, donor, list, count, limit, overlay: nil) }
}

@_cdecl("neiro_bank_overlay_presets")
public func overlayPresets(_ base: OpaquePointer?, _ donor: OpaquePointer?,
                           _ list: UnsafePointer<NeiroPresetImport>?, _ count: Int,
                           _ keys: UnsafePointer<NeiroKeyMapping>?, _ keyCount: Int,
                           _ limit: Int, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        try importing(base, donor, list, count, limit, overlay: PresetOverlay(keys, keyCount))
    }
}

private func importing(_ base: OpaquePointer?, _ donor: OpaquePointer?,
                       _ list: UnsafePointer<NeiroPresetImport>?, _ count: Int, _ limit: Int,
                       overlay: PresetOverlay?) throws -> OpaquePointer {
    guard let base, let donor, let list, (1...65_536).contains(count), limit != 0 else {
        throw Failure(NEIRO_ERROR_ARGUMENT, "Expected two banks, 1-65536 imports and a positive PCM byte limit")
    }
    let entries = UnsafeBufferPointer(start: list, count: count)
    var destinations: [ImportAddress: ImportAddress] = [:]
    for entry in entries {
        let source = ImportAddress(entry.source)
        if let prior = destinations.updateValue(source, forKey: ImportAddress(entry.destination)), prior != source {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Conflicting sources for a preset destination")
        }
    }
    let original = UnsafePointer<Bank>(base).pointee
    let storage = Storage(parent: original.storage.takeUnretainedValue())
    return try entries.map(\.source).withUnsafeBufferPointer {
        try storage.importing(into: original, from: UnsafePointer<Bank>(donor).pointee, $0,
                              destinations: destinations, overlay: overlay, limit: UInt(bitPattern: limit))
    }
}

@_cdecl("neiro_bank_decoded_bytes")
public func bankDecodedBytes(_ bank: OpaquePointer?) -> Int {
    guard let bank else { return 0 }
    return UnsafePointer<Bank>(bank).pointee.decodedBytes
}
