// SPDX-License-Identifier: MIT
import NeiroCore

// Count aliases as well as splits. A later preparation can materialize all
// of them at once, so use the loader's expansion limits before allocating.
struct RegionBudget {
    private var zones = 0, modulators = 0

    mutating func add(_ r: borrowing Region, copies: Int = 1) throws {
        zones += copies
        try validate(zones <= 524_288, "Too many expanded instrument zones")
        modulators += copies * (r.modulators.count + r.defaultMask.nonzeroBitCount)
        try validate(modulators <= 8_000_000, "Too many expanded modulators")
    }
}

private func bits(_ low: Int, _ high: Int) -> UInt128 {
    (UInt128.max << low) & (UInt128.max >> (127 - high))
}

// This exists only during loading. The resulting bank has ordinary regions,
// so file playback, scanning, and the live renderer see identical ranges.
struct PresetOverlay {
    private var sources: UInt128 = 0
    private var destinations = [UInt128](repeating: 0, count: 128)

    init(_ keys: UnsafePointer<NeiroKeyMapping>?, _ count: Int) throws {
        if keys == nil && count == 0 { return }
        guard let keys, (1...128).contains(count) else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Expected 1-128 key mappings")
        }
        var assigned: UInt128 = 0
        for key in UnsafeBufferPointer(start: keys, count: count) {
            let source = Int(key.source), target = Int(key.destination)
            guard source < 128, target < 128 else {
                throw Failure(NEIRO_ERROR_ARGUMENT, "Expected MIDI keys from 0 to 127")
            }
            let bit = UInt128(1) << target
            guard assigned & bit == 0 || destinations[source] & bit != 0 else {
                throw Failure(NEIRO_ERROR_ARGUMENT, "Conflicting sources for a destination key")
            }
            assigned |= bit
            sources |= 1 << source
            destinations[source] |= bit
        }
    }

    // Select regions before planning PCM. A mapped snare should not charge
    // the host for all the other instruments in the donor kit.
    func projected(_ donor: Bank, _ selection: UnsafeBufferPointer<NeiroPresetAddress>,
                   using scratch: Storage) throws -> Bank {
        guard sources != 0 else { return donor }
        var indices = Set<Int>()
        for entry in selection {
            guard let preset = donor.find(Int(entry.bank), Int(entry.program)) else {
                throw Failure(NEIRO_ERROR_MISSING_PRESET, "Selected preset not found")
            }
            indices.insert(preset - donor.presets.baseAddress!)
        }
        var budget = RegionBudget(), presets: [Preset] = []
        for index in indices.sorted() {
            let preset = donor.presets[index]
            var covered: UInt128 = 0, count = 0
            for r in preset.regions where r.highVelocity > 0 {
                var keys = sources & bits(r.lowKey, r.highKey)
                covered |= keys
                while keys != 0 {
                    let copies = destinations[keys.trailingZeroBitCount].nonzeroBitCount
                    try budget.add(r, copies: copies)
                    count += copies
                    keys &= keys &- 1
                }
            }
            guard covered == sources else {
                throw Failure(NEIRO_ERROR_ARGUMENT, "A selected key has no region in the donor preset")
            }
            let layers = try scratch.allocate(Region.self, count: count)
            var next = layers
            for r in preset.regions where r.highVelocity > 0 {
                var keys = sources & bits(r.lowKey, r.highKey)
                while keys != 0 {
                    let source = keys.trailingZeroBitCount
                    var targets = destinations[source]
                    while targets != 0 {
                        let target = targets.trailingZeroBitCount
                        var layer = r
                        layer.lowKey = target
                        layer.highKey = target
                        if target != source && !(0...127).contains(layer.gen[.forcedKey]) {
                            layer.gen[.forcedKey] = Float(source)
                        }
                        next.initialize(to: layer)
                        next += 1
                        targets &= targets &- 1
                    }
                    keys &= keys &- 1
                }
            }
            presets.append(Preset(bank: preset.bank, program: preset.program, name: preset.name,
                                  regions: .init(start: layers, count: count)))
        }
        return Bank(storage: .passUnretained(scratch), name: donor.name, bitDepth: donor.bitDepth,
                    presets: try scratch.copy(presets), layout: donor.layout, high: donor.high, low: donor.low,
                    decodedBytes: donor.decodedBytes)
    }

    // Subtract the union of donor ranges from each original layer. Adjacent
    // keys with the same remaining velocities share a single set of splits.
    // Keep the order within each bank, including stereo and crossfade pairs.
    func merged(_ base: Preset, _ patch: Preset, in storage: Storage,
                budget: inout RegionBudget) throws -> Preset {
        var covered = [UInt128](repeating: 0, count: 128)
        for r in patch.regions {
            let velocities = bits(r.lowVelocity, r.highVelocity)
            for key in r.lowKey...r.highKey { covered[key] |= velocities }
        }
        var layers: [Region] = []
        for r in base.regions {
            let velocities = bits(r.lowVelocity, r.highVelocity)
            var first = r.lowKey
            while first <= r.highKey {
                var remaining = velocities & ~covered[first]
                var end = first + 1
                while end <= r.highKey && velocities & ~covered[end] == remaining { end += 1 }
                while remaining > 1 {
                    let low = remaining.trailingZeroBitCount
                    let high = low + (~(remaining >> low)).trailingZeroBitCount - 1
                    remaining &= ~bits(low, high)
                    if high == 0 { continue }
                    try budget.add(r)
                    var layer = r
                    layer.lowKey = first
                    layer.highKey = end - 1
                    layer.lowVelocity = low
                    layer.highVelocity = high
                    layers.append(layer)
                }
                first = end
            }
        }
        layers.append(contentsOf: patch.regions)
        return try storage.indexedPreset(bank: base.bank, program: base.program, name: base.name,
                                         regions: storage.copy(layers))
    }
}
