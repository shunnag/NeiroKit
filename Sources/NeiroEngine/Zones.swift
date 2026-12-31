// SPDX-License-Identifier: MIT
import NeiroCore

private extension Generator {
    // Address and sample properties are absolute, instrument-only values.
    var acceptsPresetOffset: Bool {
        switch self {
        case .startOffset, .endOffset, .loopStartOffset, .loopEndOffset,
             .startCoarse, .endCoarse, .loopStartCoarse, .loopEndCoarse,
             .forcedKey, .forcedVelocity, .sampleID, .modes, .exclusiveClass, .rootKey:
            false
        default: true
        }
    }
}

private extension Generators {
    // Swift can lower a 64-lane addition to a scalar loop with a copy
    // at every index. Use four 16-lane sums to keep the additions vectorized.
    static func + (a: Self, b: Self) -> Self {
        func sum(_ x: SIMD32<Float>, _ y: SIMD32<Float>) -> SIMD32<Float> {
            SIMD32(lowHalf: x.lowHalf + y.lowHalf, highHalf: x.highHalf + y.highHalf)
        }
        return Self(values: SIMD64(lowHalf: sum(a.values.lowHalf, b.values.lowHalf),
                                   highHalf: sum(a.values.highHalf, b.values.highHalf)))
    }
}

private struct Zone {
    var gen = Generators()
    var link: Int?
    var mods: [Modulator] = []

    init(preset: Bool) {
        gen[.keyRange] = 0x7f00
        gen[.velRange] = 0x7f00
        guard !preset else { return }
        gen[.filterCutoff] = 13_500
        for g: Generator in [.modLFODelay, .vibLFODelay,
                             .modDelay, .modAttack, .modHold, .modDecay, .modRelease,
                             .volDelay, .volAttack, .volHold, .volDecay, .volRelease] {
            gen[g] = -12_000
        }
        gen[.forcedKey] = -1
        gen[.forcedVelocity] = -1
        gen[.rootKey] = -1
        gen[.scaleTuning] = 100
    }

    mutating func add(_ mod: Modulator) {
        if let i = mods.firstIndex(where: { $0.matches(mod) }) { mods[i] = mod }
        else { mods.append(mod) }
    }

    @inline(__always)
    func intersect(_ g: Generator, with other: Zone) -> ClosedRange<Int>? {
        let x = Int(gen[g]), y = Int(other.gen[g])
        let low = max(x & 255, y & 255)
        let high = min(127, min(x >> 8, y >> 8))
        return low <= high ? low...high : nil
    }
}

// Validate the monotone indices, including terminal records, once. A zone
// is then the half-open interval between two adjacent validated indices.
private struct Zones {
    let headers, bags, generators, modulators: Chunk
    let stride, count: Int
    let link: Generator

    init(_ tables: Chunk, preset: Bool) throws {
        headers = try tables.child(preset ? "phdr" : "inst")
        bags = try tables.child(preset ? "pbag" : "ibag")
        generators = try tables.child(preset ? "pgen" : "igen")
        modulators = try tables.child(preset ? "pmod" : "imod")
        stride = preset ? 38 : 22
        count = try headers.records(stride)
        link = preset ? .instrument : .sampleID
        let bagCount = try bags.records(4)
        let genCount = try generators.records(4)
        let modCount = modulators.size == 0 ? 0 : try modulators.records(10)
        for i in 0..<count {
            try validate(bag(i) < bagCount && (i == 0 || bag(i) >= bag(i - 1)), "Invalid SF2 zone index")
        }
        for i in 0..<bagCount {
            try validate(gen(i) <= genCount && mod(i) <= modCount &&
                         (i == 0 || (gen(i) >= gen(i - 1) && mod(i) >= mod(i - 1))), "Invalid SF2 bag index")
        }
    }

    func header(_ i: Int) -> Chunk { headers.slice(i * stride, stride) }
    func bag(_ i: Int) -> Int { headers.u16(i * stride + (link == .instrument ? 24 : 20)) }
    func gen(_ i: Int) -> Int { bags.u16(i * 4) }
    func mod(_ i: Int) -> Int { bags.u16(i * 4 + 2) }

    func visit(_ index: Int, _ body: (Zone, Int) throws -> Void) throws {
        try validate(index + 1 < count, "Invalid instrument index")
        let first = bag(index), last = bag(index + 1)
        var global = Zone(preset: link == .instrument)
        for b in first..<last {
            var zone = global
            // Write the validated generator slot directly. A variable
            // SIMD index can otherwise copy all 64 slots per operator.
            withUnsafeMutableBytes(of: &zone.gen.values) { bytes in
                for i in gen(b)..<gen(b + 1) {
                    guard let g = Generator(rawValue: generators.u16(i * 4)), g != .count,
                          link != .instrument || g.acceptsPresetOffset else { continue }
                    let raw = generators.u16(i * 4 + 2)
                    if g == link { zone.link = raw }
                    let value = g == link || g == .keyRange || g == .velRange
                        ? Float(raw) : Float(Int16(truncatingIfNeeded: raw))
                    bytes.storeBytes(of: value, toByteOffset: g.rawValue * MemoryLayout<Float>.stride, as: Float.self)
                }
            }
            try validate(mod(b + 1) - mod(b) <= 256, "Too many modulators in one zone")
            for i in mod(b)..<mod(b + 1) {
                let m = i * 10
                let dest = modulators.u16(m + 2)
                if dest >= Generator.count.rawValue { continue }
                zone.add(Modulator(source: UInt16(modulators.u16(m)), destination: UInt16(dest),
                                   amount: Int16(truncatingIfNeeded: modulators.u16(m + 4)),
                                   amountSource: UInt16(modulators.u16(m + 6)),
                                   transform: UInt16(modulators.u16(m + 8))))
            }
            if let target = zone.link { try body(zone, target) }
            else if b == first { global = zone }
        }
    }
}

// Some writers (including OpenJDK's generated bank) leave every sample
// type and link at zero. Only infer mono for a whole untyped PCM pool.
// Otherwise silent placeholders in an existing bank could start playing.
private func allowsImplicitMono(_ headers: Chunk, count: Int, points: Int) throws -> Bool {
    var untyped = true
    for i in 0..<count {
        let p = 46 * i
        let type = headers.u16(p + 44)
        guard type & 0x10 == 0 else {
            throw Failure(NEIRO_ERROR_UNSUPPORTED, "Compressed SoundFont samples are unsupported")
        }
        if untyped {
            untyped = type == 0 && headers.u16(p + 42) == 0 &&
                headers.u32(p + 20) < headers.u32(p + 24) && headers.u32(p + 24) <= points &&
                (1...768_000).contains(headers.u32(p + 36))
        }
    }
    return untyped
}

private extension Region {
    init?(preset: Zone, instrument: Zone, header: Chunk, points: Int, velocitySwitch: Bool,
          implicitMono: Bool, storage: Storage) throws {
        guard let keys = instrument.intersect(.keyRange, with: preset),
              let velocities = instrument.intersect(.velRange, with: preset) else { return nil }
        switch header.u16(44) {
        case 1, 2, 4, 8: break
        case 0 where implicitMono: break
        default: return nil
        }
        lowKey = keys.lowerBound
        highKey = keys.upperBound
        lowVelocity = velocities.lowerBound
        highVelocity = velocities.upperBound
        gen = instrument.gen + preset.gen
        func address(_ offset: Int, _ fine: Generator, _ coarse: Generator) -> Int {
            let sample = header.u32(offset) + Int(gen[fine]) + Int(gen[coarse]) * 32_768
            return min(points, max(0, sample))
        }
        poolOffset = address(20, .startOffset, .startCoarse)
        length = address(24, .endOffset, .endCoarse) - poolOffset
        loopBegin = address(28, .loopStartOffset, .loopStartCoarse) - poolOffset
        loopEnd = address(32, .loopEndOffset, .loopEndCoarse) - poolOffset
        sampleRate = header.u32(36)
        guard length > 0, (1...768_000).contains(sampleRate) else { return nil }
        if loopBegin < 0 || loopEnd > length || loopBegin >= loopEnd { gen[.modes] = 0 }
        if !(0...127).contains(gen[.rootKey]) {
            gen[.rootKey] = header.bytes[40] <= 127 ? Float(header.bytes[40]) : 60
        }
        correction = Int(Int8(bitPattern: header.bytes[41]))

        // Sound Blaster hardware drops about 2 dB per 50 stored units.
        // Convert the signed sum once. Modulators already use centibels.
        gen[.attenuation] *= 0.4
        if velocitySwitch { filterVelocityLimit = 63 }
        for (i, route) in Modulator.defaults.enumerated() {
            let switched = velocitySwitch && i == Modulator.Route.cutoff.rawValue
            let original = switched ? Modulator.switchedCutoff : route
            if !instrument.mods.contains(where: { $0.matches(original) }) { defaultMask |= 1 << i }
        }
        // A zero instrument route still disables a matching default.
        if !instrument.mods.isEmpty || !preset.mods.isEmpty {
            let routes = (instrument.mods + preset.mods).filter { $0.amount != 0 }
            setModulators(try storage.copy(routes))
        }
    }
}

extension Storage {
    func parse(_ file: Chunk) throws -> OpaquePointer {
        try file.validateHeader(length: file.size)
        let riff = file.slice(12, file.u32(4) - 4)
        let info = try riff.child("LIST", list: "INFO")
        let version = try info.child("ifil")
        try validate(version.size >= 4, "Missing SoundFont version")
        guard version.u16(0) == 2 else {
            throw Failure(NEIRO_ERROR_UNSUPPORTED, "Only SoundFont 2.x PCM banks are supported")
        }
        let name = try info.child("INAM").label(in: self, limit: 256)
        let pool = try riff.child("LIST", list: "sdta")
        let high = try pool.child("smpl")
        try validate(high.size > 0 && high.size % 2 == 0, "Invalid SF2 sample pool")
        let low = try pool.child("sm24")
        let points = high.size / 2
        let velocitySwitch = version.u16(2) == 1
        let useLow = version.u16(2) >= 4 && (low.size == points || low.size == points + (points & 1))

        let tables = try riff.child("LIST", list: "pdta")
        let ph = try Zones(tables, preset: true)
        let ih = try Zones(tables, preset: false)
        let samples = try tables.child("shdr")
        let sampleCount = try samples.records(46) - 1
        let implicitMono = try allowsImplicitMono(samples, count: sampleCount, points: points)
        var expanded = 0, modCount = 0
        var presets: [Preset] = []
        var regions: [Region] = []
        for i in 0..<(ph.count - 1) {
            let h = ph.header(i)
            regions.removeAll(keepingCapacity: true)
            try ph.visit(i) { preset, instrument in
                try ih.visit(instrument) { zone, sample in
                    try validate(sample < sampleCount, "Invalid SF2 sample index")
                    expanded += 1
                    try validate(expanded <= 524_288, "Too many expanded instrument zones")
                    if let r = try Region(preset: preset, instrument: zone, header: samples.slice(46 * sample, 46),
                                          points: points, velocitySwitch: velocitySwitch,
                                          implicitMono: implicitMono, storage: self) {
                        modCount += r.modulators.count + r.defaultMask.nonzeroBitCount
                        try validate(modCount <= 8_000_000, "Too many expanded modulators")
                        regions.append(r)
                    }
                }
            }
            guard !regions.isEmpty else { continue }
            presets.append(try Preset(bank: h.u16(22), program: h.u16(20), name: h.label(in: self),
                                      regions: copy(regions)))
        }
        try validate(!presets.isEmpty, "No playable PCM presets in this SoundFont")
        presets.sort { ($0.bank, $0.program) < ($1.bank, $1.program) }
        let table = try copy(presets)
        let bank = Bank(storage: .passUnretained(self), name: name, bitDepth: useLow ? 24 : 16,
                        presets: table, layout: ToneLayout(table), high: high.bytes.baseAddress,
                        low: useLow ? low.bytes.baseAddress!.assumingMemoryBound(to: UInt8.self) : nil)
        return try handle(bank)
    }
}
