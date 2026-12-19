// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

private extension Region {
    var poolEnd: Int { poolOffset + length }
}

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

private extension Storage {
    func copyName(_ name: UnsafePointer<CChar>) throws -> UnsafePointer<CChar> {
        try copy(.init(start: name, count: strlen(name) + 1)).baseAddress!
    }

    func prepare(_ source: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                 limit: UInt) throws -> OpaquePointer {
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
        var ranges: [UnsafeMutablePointer<Region>] = []
        for index in indices.sorted() {
            let preset = source.presets[index]
            let count = preset.regions.count
            let base = try allocate(Region.self, count: count)
            let groups = count < 32 ? nil : try buffer(repeating: UInt64(0), count: ((count + 63) / 64) * 256)
            for i in 0..<count {
                var r = preset.regions[i]
                r.setModulators(try copy(r.modulators))
                (base + i).initialize(to: r)
                ranges.append(base + i)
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
        ranges.sort { $0.pointee.poolOffset < $1.pointee.poolOffset }
        var end = 0, points = 0
        for r in ranges where r.pointee.poolEnd > end {
            points += r.pointee.poolEnd - max(end, r.pointee.poolOffset)
            end = r.pointee.poolEnd
        }
        let bytes = points * MemoryLayout<Float>.stride
        guard UInt(bytes) <= limit else {
            throw Failure(NEIRO_ERROR_OUT_OF_MEMORY, "Selected presets exceed the PCM byte limit")
        }
        let samples = try allocate(Float.self, count: points)
        var filled = 0
        end = 0
        for r in ranges {
            end = max(end, r.pointee.poolOffset)
            let shared = end - r.pointee.poolOffset
            let offset = filled - shared
            if end < r.pointee.poolEnd {
                source.decode(r.pointee, from: shared, to: samples + filled)
                filled += r.pointee.poolEnd - end
                end = r.pointee.poolEnd
            }
            r.pointee.pcm = UnsafePointer(samples + offset)
        }
        let bank = Bank(storage: .passUnretained(self), name: try copyName(source.name),
                        bitDepth: source.bitDepth, presets: try copy(presets),
                        layout: source.layout, preparedBytes: bytes)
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
