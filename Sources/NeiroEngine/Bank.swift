// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

// SoundFont 2.04, section 8.1. Reserved indices are skipped.
enum Generator: Int {
    case startOffset, endOffset, loopStartOffset, loopEndOffset, startCoarse
    case modLFOPitch, vibLFOPitch, modEnvPitch, filterCutoff, filterQ
    case modLFOFilter, modEnvFilter, endCoarse, modLFOVolume
    case chorus = 15, reverb, pan
    case modLFODelay = 21, modLFOFrequency, vibLFODelay, vibLFOFrequency
    case modDelay, modAttack, modHold, modDecay, modSustain, modRelease, modKeyHold, modKeyDecay
    case volDelay, volAttack, volHold, volDecay, volSustain, volRelease, volKeyHold, volKeyDecay
    case instrument, keyRange = 43, velRange, loopStartCoarse, forcedKey, forcedVelocity
    case attenuation, loopEndCoarse = 50, coarseTune, fineTune, sampleID, modes
    case scaleTuning = 56, exclusiveClass, rootKey, count
}

// A region's signed sums fit exactly in Float32. Keeping the base values
// inline avoids integer conversion or copy-on-write on every controller.
struct Generators {
    var values = SIMD64<Float>()
    subscript(_ index: Generator) -> Float {
        get { values[index.rawValue] }
        set { values[index.rawValue] = newValue }
    }
}

struct Modulator {
    let source, destination: UInt16
    let amount: Int16
    let amountSource, transform: UInt16

    func matches(_ other: Self) -> Bool {
        source == other.source && destination == other.destination &&
        amountSource == other.amountSource && transform == other.transform
    }

    // Compile constant routes so the render thread needs no array access.
    enum Route: Int, CaseIterable {
        case velocity, cutoff, pressure, wheel, volume, pan, expression, reverb, chorus, bend

        @inline(__always)
        var modulator: Modulator {
            switch self {
            case .velocity: .route(0x0502, .attenuation, 960)
            case .cutoff: .route(0x0102, .filterCutoff, -2400)
            case .pressure: .route(0x000d, .vibLFOPitch, 50)
            case .wheel: .route(0x0081, .vibLFOPitch, 50)
            case .volume: .route(0x0587, .attenuation, 960)
            // The built-in CC10 response spans -500...+500 pan units.
            // An explicit bank route can move a stereo pair twice as far.
            case .pan: .route(0x028a, .pan, 500)
            case .expression: .route(0x058b, .attenuation, 960)
            case .reverb: .route(0x00db, .reverb, 200)
            case .chorus: .route(0x00dd, .chorus, 200)
            case .bend: .route(0x020e, .fineTune, 12700, 0x0010)
            }
        }
    }

    static let defaults = Route.allCases.map(\.modulator)
    // SF2 2.01 §8.4.2 adds a negative unipolar velocity switch. Its
    // direction and type bits encode 0x0d02. In 2.04 it is absent.
    static let switchedCutoff = route(0x0102, .filterCutoff, -2400, 0x0d02)

    @inline(__always)
    private static func route(_ source: UInt16, _ destination: Generator,
                              _ amount: Int16, _ secondary: UInt16 = 0) -> Self {
        Self(source: source, destination: UInt16(destination.rawValue), amount: amount,
             amountSource: secondary, transform: 0)
    }
}

extension Modulator {
    // Precompute which continuous messages need a full generator pass.
    // A second source can be just as dynamic as the first. A constant
    // route to a destination rebuilt by the fast path must also survive.
    var affectedControls: UInt8 {
        func input(_ op: UInt16) -> UInt8 {
            switch op & 255 {
            case 14: ControlChanges.pitch
            case 13, 0x81: ControlChanges.vibrato
            case 0x82, 0x84, 0x8d: ControlChanges.auxiliary
            case 0x87, 0x8b: ControlChanges.level
            case 0x8a: ControlChanges.pan
            case 0xdb, 0xdd, 0xde: ControlChanges.sends
            default: 0
            }
        }
        let output: UInt8 = switch Generator(rawValue: Int(destination)) {
        case .coarseTune, .fineTune, .scaleTuning: ControlChanges.pitch
        case .vibLFOPitch: ControlChanges.vibrato
        case .attenuation: ControlChanges.level
        case .pan: ControlChanges.pan
        case .reverb, .chorus: ControlChanges.sends
        default: 0
        }
        return input(source) | input(amountSource) | output
    }
}

struct Region {
    var lowKey = 0, highKey = 127, lowVelocity = 0, highVelocity = 127
    // Advance the fractional cursor from zero in every region. Only
    // accesses to the mapped sample pool need the physical offset.
    var poolOffset = 0, length = 0, loopBegin = 0, loopEnd = 0, sampleRate = 0
    var correction = 0
    var gen = Generators()
    var defaultMask: UInt16 = 0
    // Upper bound of the implicit velocity-to-cutoff modulator.
    var filterVelocityLimit: UInt8 = 127
    private(set) var fullUpdateFor: UInt8 = 0
    private(set) var modulators = UnsafeBufferPointer<Modulator>(start: nil, count: 0)

    // Property observers can be skipped in an initializer. Install both
    // the routes and the mask explicitly for mapped and prepared regions.
    mutating func setModulators(_ routes: UnsafeBufferPointer<Modulator>) {
        modulators = routes
        let initial: UInt8 = routes.isEmpty ? 0 : ControlChanges.latched
        fullUpdateFor = routes.reduce(initial) { $0 | $1.affectedControls }
    }

    // A prepared buffer starts at the region's first sample.
    var pcm: UnsafePointer<Float>?
}

typealias Tone = UnsafePointer<Preset>
typealias Layer = UnsafePointer<Region>

struct Preset {
    let bank, program: Int
    let name: UnsafePointer<CChar>
    let regions: UnsafeBufferPointer<Region>
    let label: LabelHints
    private(set) var sharedXGKeys: UInt32 = 0
    private(set) var standardXG = false
    private(set) var gsDrumKeys: UInt128 = 0
    private(set) var gsKit = GSKitHints()
    // Single-preset substitutes for kit notes use a nearby sample root.
    // Prefer middle C for a multi-sampled instrument.
    let percussionKey: Int

    // Compute only the external edges. Key switches and velocity
    // gaps inside the preset remain gaps. A forced or unpitched zone
    // at either end prevents extrapolation on that side.
    private(set) var firstKey: UInt8 = 0
    private(set) var lastKey: UInt8 = 127

    private mutating func findEdges() {
        var low = 127, high = 0
        var lower = true, upper = true
        for region in regions where region.highVelocity > 0 {
            let followsKey = region.gen[.scaleTuning] == 100 &&
                !(0...127).contains(region.gen[.forcedKey])
            if region.lowKey < low {
                low = region.lowKey
                lower = followsKey
            } else if region.lowKey == low && !followsKey { lower = false }
            if region.highKey > high {
                high = region.highKey
                upper = followsKey
            } else if region.highKey == high && !followsKey { upper = false }
        }
        if low < high {
            if lower { firstKey = UInt8(low) }
            if upper { lastKey = UInt8(high) }
        }
    }

    init(bank: Int, program: Int, name: UnsafePointer<CChar>, regions: UnsafeBufferPointer<Region>) {
        self.bank = bank
        self.program = program
        self.name = name
        self.regions = regions
        self.label = LabelHints(name)
        let r = regions.first { $0.lowKey <= 60 && $0.highKey >= 60 } ?? regions.first
        percussionKey = r.map { min($0.highKey, max($0.lowKey, Int($0.gen[.rootKey]))) } ?? 60
        if bank != 128 && program < 120 { findEdges() }
        if bank == 128 {
            gsDrumKeys = PercussionMap.gsDrumKeys(self)
            gsKit = GSKitHints(self)
            (standardXG, sharedXGKeys) = PercussionMap.xgKit(self)
        }
    }

    // Two masks for each group of 64 layers, indexed by MIDI key and velocity.
    var groups = UnsafeBufferPointer<UInt64>(start: nil, count: 0)

    func play(key: Int, velocity: Int, start: (Layer) -> Bool) {
        let layers = regions.baseAddress!
        if groups.isEmpty {
            for i in 0..<regions.count {
                let layer = layers + i
                guard key >= layer.pointee.lowKey, key <= layer.pointee.highKey,
                      velocity >= layer.pointee.lowVelocity, velocity <= layer.pointee.highVelocity else { continue }
                if !start(layer) { return }
            }
            return
        }
        var group = 0
        while group < groups.count {
            var bits = groups[group + key] & groups[group + 128 + velocity]
            while bits != 0 {
                let first = (group / 256) * 64
                if !start(layers + (first + bits.trailingZeroBitCount)) { return }
                bits &= bits &- 1
            }
            group += 256
        }
    }
}

struct Bank {
    let storage: Unmanaged<Storage>
    let name: UnsafePointer<CChar>
    let bitDepth: Int
    let presets: UnsafeBufferPointer<Preset>
    let layout: ToneLayout
    var high: UnsafeRawPointer?
    var low: UnsafePointer<UInt8>?
    var decodedBytes = 0
    var preparedBytes: Int { high == nil ? decodedBytes : 0 }

    func find(_ number: Int, _ program: Int) -> Tone? {
        Self.find(number, program, in: presets)
    }

    static func find(_ number: Int, _ program: Int, in presets: UnsafeBufferPointer<Preset>) -> Tone? {
        var low = 0, high = presets.count
        while low < high {
            let mid = (low + high) / 2
            let p = presets[mid]
            if p.bank < number || (p.bank == number && p.program < program) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < presets.count, presets[low].bank == number,
              presets[low].program == program else { return nil }
        return presets.baseAddress! + low
    }

    // The loader bounds each region by the SF2 sample count. Decode its
    // contiguous window in one pass and test the bit depth only once.
    // Keep the decoder separate so both span processors can be inlined.
    @inline(never)
    func decode(start: Int, count: Int, into output: UnsafeMutablePointer<Float>) {
        let hi = high! + start * 2
        if let low {
            let bytes = low + start
            for i in 0..<count {
                let x = hi.loadUnaligned(fromByteOffset: i &* 2, as: Int16.self)
                output[i] = Float(Int32(x) * 256 + Int32(bytes[i])) * (1 / 8_388_608)
            }
        } else {
            for i in 0..<count {
                output[i] = Float(hi.loadUnaligned(fromByteOffset: i &* 2, as: Int16.self)) * (1 / 32_768)
            }
        }
    }

    @inline(__always)
    func sample(_ region: borrowing Region, _ index: Int) -> Float {
        if let pcm = region.pcm { return pcm[index] }
        let offset = region.poolOffset + index
        let hi = high!.loadUnaligned(fromByteOffset: offset * 2, as: Int16.self)
        return Float(Int32(hi) * 256 + Int32(low?[offset] ?? 0)) * (1 / 8_388_608)
    }
}

@_cdecl("neiro_bank_free")
public func freeBank(_ handle: OpaquePointer?) {
    guard let handle else { return }
    UnsafePointer<Bank>(handle).pointee.storage.release()
}

@_cdecl("neiro_bank_name")
public func bankName(_ handle: OpaquePointer?) -> UnsafePointer<CChar>? {
    guard let handle else { return nil }
    return UnsafePointer<Bank>(handle).pointee.name
}

@_cdecl("neiro_bank_bit_depth")
public func bankDepth(_ handle: OpaquePointer?) -> UInt32 {
    guard let handle else { return 0 }
    return UInt32(UnsafePointer<Bank>(handle).pointee.bitDepth)
}

@_cdecl("neiro_bank_prepared_bytes")
public func bankPreparedBytes(_ handle: OpaquePointer?) -> Int {
    guard let handle else { return 0 }
    return UnsafePointer<Bank>(handle).pointee.preparedBytes
}

@_cdecl("neiro_bank_preset_count")
public func bankPresetCount(_ handle: OpaquePointer?) -> Int {
    guard let handle else { return 0 }
    return UnsafePointer<Bank>(handle).pointee.presets.count
}

@_cdecl("neiro_bank_preset")
public func bankPreset(_ handle: OpaquePointer?, _ index: Int, _ number: UnsafeMutablePointer<UInt16>?,
                       _ program: UnsafeMutablePointer<UInt16>?) -> UnsafePointer<CChar>? {
    guard let handle else { return nil }
    let presets = UnsafePointer<Bank>(handle).pointee.presets
    guard presets.indices.contains(index) else { return nil }
    let p = presets[index]
    number?.pointee = UInt16(p.bank)
    program?.pointee = UInt16(p.program)
    return p.name
}

@_cdecl("neiro_bank_has_region")
public func bankHasRegion(_ handle: OpaquePointer?, _ number: UInt16, _ program: UInt16,
                          _ key: Int32, _ velocity: Int32) -> Int32 {
    guard let handle, (-1...127).contains(key), velocity == -1 || (1...127).contains(velocity),
          let tone = UnsafePointer<Bank>(handle).pointee.find(Int(number), Int(program)) else { return 0 }
    let regions = tone.pointee.regions
    for i in regions.indices where regions[i].highVelocity > 0 {
        if key >= 0 && (key < regions[i].lowKey || key > regions[i].highKey) { continue }
        if velocity >= 0 && (velocity < regions[i].lowVelocity || velocity > regions[i].highVelocity) { continue }
        return 1
    }
    return 0
}
