// SPDX-License-Identifier: MIT
import Foundation
internal import NeiroCore

/// Initial interpretation for a stream without a mode message. A GS Reset
/// selects the preferred GS model (SC-88Pro by default). An explicitly
/// selected XGlite receiver keeps its voice map on GM and XG System On.
public enum MIDIProfile: String, CaseIterable, Codable, Sendable {
    case automatic, gm, sc55, sc55Map, sc88, sc88Pro, xg
    /// SF2 approximation. MT-32, CM-32L and the LA section of CM-64.
    /// Channels 2 through 9 initially receive tones and channel 10 receives rhythm.
    case mt32
    /// PSR-E373 XGlite voices, shared XG panel variations and GM base programs.
    case xgLite
    /// PSR-E473 XGlite and shared XG panel voices with the same MIDI receiver.
    case xgLiteExtended
    /// GM2 tone selection. CC0 121 selects melodic voices and 120 selects kits.
    /// CC32 selects a variation. The receiver checks packed banks and named
    /// equivalents before falling back to the same GM program.
    case gm2

    /// Uses CC32 for melodic variations and supports SFX and SFX-kit mappings.
    public var isXG: Bool { self == .xg || self == .xgLite || self == .xgLiteExtended }
}

/// Melodic variation and percussion programs occupy separate namespaces.
public enum MIDIToneKind: String, CaseIterable, Codable, Sendable {
    case melodic, drum, sfx, sfxKit
    /// VL-XG (CC32 112...119) or board (0...3) mapped to an SF2 preset.
    case vl
    /// Monophonic XG SG melody (CC0 82, CC32 0). Uses a SoundFont without singing lyrics.
    /// After SG Part Assign, only parts with an assigned board accept SG notes.
    case sg
}

/// How the last request was resolved, independent of the PCM that it produces.
public enum MIDIResolution: String, CaseIterable, Sendable {
    case exact, rule, alias, fallback, retained, silent, direct
}

/// Why the original request could not be used directly. An unknown program
/// is absent from the device map. A missing preset is absent from this SF2.
public enum MIDISubstitutionReason: String, CaseIterable, Sendable {
    case unknownProgram, unknownBank, missingPreset, conflictingPreset, unusedMSB, drumBank
}

public enum MIDIPort: UInt8, CaseIterable, Sendable {
    case a = 0, b = 1
}

public struct SoundFontAddress: Hashable, Codable, Sendable {
    public let bank: UInt16
    public let program: UInt16
    public init(bank: UInt16, program: UInt16) {
        self.bank = bank
        self.program = program
    }

    /// Read zero-based SoundFont addresses, for example "0:0, 0:4, 128:0".
    /// This checks the syntax only. Importing checks the selected donor.
    /// Repeated addresses keep the order of their first occurrence.
    public static func parseList(_ text: String) throws -> [Self] {
        let maximum = 65_536
        let fields = text.split(separator: ",", maxSplits: maximum, omittingEmptySubsequences: false)
        guard fields.count <= maximum else {
            throw NeiroError.invalidMapping("Expected up to 65,536 SoundFont addresses.")
        }
        var seen = Set<Self>(), result: [Self] = []
        for (i, field) in fields.enumerated() {
            let address = try parse(field, at: i)
            if seen.insert(address).inserted { result.append(address) }
        }
        return result
    }

    static func parse(_ field: Substring, at i: Int) throws -> Self {
        func number(_ string: Substring) -> UInt16? {
            let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty && value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return UInt16(value)
        }
        let pair = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2, let bank = number(pair[0]), let pc = number(pair[1]) else {
            throw NeiroError.invalidMapping("Expected BANK:PROGRAM at entry \(i + 1).")
        }
        return Self(bank: bank, program: pc)
    }
}

/// The SF2 preset, lookup key and velocity before layer-specific generators.
public struct MIDINoteTarget: Hashable, Sendable {
    public let preset: SoundFontAddress
    public let key: UInt8
    public let velocity: UInt8
}

/// A rule for the effective map after decoding bank select. Melodic GM2 and
/// XG variations use CC32. GS variations use CC0. A nil destination
/// intentionally silences the address (JSON must contain "target": null).
public struct MIDIMapping: Equatable, Codable, Sendable {
    public let map: MIDIProfile
    public let kind: MIDIToneKind
    public let variation: UInt8
    public let program: UInt8
    public let target: SoundFontAddress?

    public init(map: MIDIProfile, kind: MIDIToneKind = .melodic, variation: UInt8 = 0,
                program: UInt8, target: SoundFontAddress?) {
        self.map = map
        self.kind = kind
        self.variation = variation
        self.program = program
        self.target = target
    }

    private enum CodingKeys: String, CodingKey { case map, kind, variation, program, target }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        map = try c.decode(MIDIProfile.self, forKey: .map)
        kind = try c.decodeIfPresent(MIDIToneKind.self, forKey: .kind) ?? .melodic
        variation = try c.decodeIfPresent(UInt8.self, forKey: .variation) ?? 0
        program = try c.decode(UInt8.self, forKey: .program)
        target = try c.decode(SoundFontAddress?.self, forKey: .target)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(map, forKey: .map)
        try c.encode(kind, forKey: .kind)
        try c.encode(variation, forKey: .variation)
        try c.encode(program, forKey: .program)
        try c.encode(target, forKey: .target)
    }
}

public struct MIDIConfiguration: Equatable, Codable, Sendable {
    public var profile: MIDIProfile
    /// Zero through fifteen. Device bytes are 10h...1Fh for GS DT1 and XG
    /// parameter changes, 00h...0Fh for XG bulk dumps.
    public var deviceNumber: UInt8
    public var mappings: [MIDIMapping]
    /// Allow GM approximations for missing MSB 81 and factory MSB 33 VL
    /// voices. Disabled by default. Explicit rules, including mutes, win.
    /// MSB 97 already permits basic programs independently of this option.
    public var useGMForMissingVL = false

    /// For pitched melodic presets, reuse an outer key's layers past
    /// the recorded range. Play them at the requested MIDI pitch.
    /// Off by default. Preserves internal gaps and velocity limits.
    public var extendMelodicRange = false

    /// Start VL pressure at source 2 (breath) and depth +63 in full XG.
    /// This affects VL tones on parts A1...A16 only. Later MIDI edits
    /// take precedence, including alternate breath modes. Off by default.
    public var useBreathForVLPressure = false

    public init(profile: MIDIProfile = .automatic, deviceNumber: UInt8 = 0, mappings: [MIDIMapping] = []) {
        self.profile = profile
        self.deviceNumber = deviceNumber
        self.mappings = mappings
    }

    private enum CodingKeys: String, CodingKey { case profile, deviceNumber, mappings, useGMForMissingVL, extendMelodicRange, useBreathForVLPressure }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(deviceNumber, forKey: .deviceNumber)
        try c.encode(mappings, forKey: .mappings)
        if useGMForMissingVL { try c.encode(true, forKey: .useGMForMissingVL) }
        if extendMelodicRange { try c.encode(true, forKey: .extendMelodicRange) }
        if useBreathForVLPressure { try c.encode(true, forKey: .useBreathForVLPressure) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decodeIfPresent(MIDIProfile.self, forKey: .profile) ?? .automatic
        deviceNumber = try c.decodeIfPresent(UInt8.self, forKey: .deviceNumber) ?? 0
        mappings = try c.decodeIfPresent([MIDIMapping].self, forKey: .mappings) ?? []
        useGMForMissingVL = try c.decodeIfPresent(Bool.self, forKey: .useGMForMissingVL) ?? false
        extendMelodicRange = try c.decodeIfPresent(Bool.self, forKey: .extendMelodicRange) ?? false
        useBreathForVLPressure = try c.decodeIfPresent(Bool.self, forKey: .useBreathForVLPressure) ?? false
    }

    public init(contentsOf url: URL) throws {
        guard url.isFileURL else { throw NeiroError.invalidMapping("Choose a local JSON file.") }
        self = try FileAccess(url).read { try JSONDecoder().decode(Self.self, from: Data(contentsOf: $0)) }
    }

    /// Check for duplicate requests, malformed addresses and missing SF2 targets.
    public func validate(for soundFont: SoundFont) throws {
        guard deviceNumber < 16, mappings.count <= 65_536 else {
            throw NeiroError.invalidMapping("Expected a device number in 0...15 and up to 65,536 rules.")
        }
        if mappings.isEmpty { return }
        let available = Set(soundFont.presets.map { SoundFontAddress(bank: $0.bank, program: $0.program) })
        var seen = Set<UInt32>()
        for (i, rule) in mappings.enumerated() {
            let isKit = rule.kind == .drum || rule.kind == .sfxKit
            let needsXG = rule.kind == .sfx || rule.kind == .sfxKit || rule.kind == .vl
            guard rule.variation < 128, rule.program < 128,
                  !needsXG || rule.map.isXG,
                  rule.kind != .sg || (rule.map == .xg && rule.variation == 0),
                  rule.kind != .vl || rule.variation <= 3 || (112...119).contains(rule.variation),
                  !(isKit || rule.map == .gm || rule.map == .mt32) || rule.variation == 0,
                  !(rule.map == .mt32 && isKit) || rule.program == 0 else {
                throw NeiroError.invalidMapping("Invalid MIDI address in rule \(i + 1).")
            }
            let key = UInt32(rule.map.code) << 24 | UInt32(rule.kind.code) << 16 |
                      UInt32(rule.variation) << 8 | UInt32(rule.program)
            guard seen.insert(key).inserted else {
                throw NeiroError.invalidMapping("Duplicate MIDI address in rule \(i + 1).")
            }
            if let target = rule.target, !available.contains(target) {
                throw NeiroError.invalidMapping("Rule \(i + 1) requires SF2 \(target.bank):\(target.program).")
            }
        }
    }

    func install(on handle: OpaquePointer, soundFont: SoundFont) throws {
        try validate(for: soundFont)
        let rules = mappings.map {
            NeiroMappingRule(map: $0.map.code, kind: $0.kind.code, variation: $0.variation,
                             program: $0.program, bank: $0.target?.bank ?? 0,
                             preset: $0.target?.program ?? 0, silent: $0.target == nil ? 1 : 0)
        }
        var options: UInt32 = 0
        if useGMForMissingVL { options |= UInt32(NEIRO_VL_GM_FALLBACK.rawValue) }
        if extendMelodicRange { options |= UInt32(NEIRO_EXTEND_MELODIC_RANGE.rawValue) }
        if useBreathForVLPressure { options |= UInt32(NEIRO_VL_BREATH_PRESSURE.rawValue) }
        let result = rules.withUnsafeBufferPointer {
            neiro_synth_configure_options(handle, UInt32(profile.code), UInt32(deviceNumber),
                                          $0.baseAddress, $0.count, options, nil)
        }
        guard result != 0 else { throw NeiroError.invalidMapping("Could not install MIDI mappings.") }
    }
}

public struct MIDIToneSelection: Equatable, Sendable {
    public let map: MIDIProfile
    public let kind: MIDIToneKind
    public let msb: UInt8
    public let lsb: UInt8
    public let program: UInt8
    public let resolution: MIDIResolution
    public let reason: MIDISubstitutionReason?
    public let target: SoundFontAddress?

    init?(_ s: NeiroSelection) {
        guard let map = MIDIProfile(code: s.map), let kind = MIDIToneKind(code: s.kind),
              let resolution = MIDIResolution(code: s.resolution) else { return nil }
        self.map = map
        self.kind = kind
        msb = s.msb
        lsb = s.lsb
        program = s.program
        self.resolution = resolution
        reason = s.reason == 0 ? nil : MIDISubstitutionReason(code: s.reason - 1)
        target = s.has_preset == 0 ? nil : SoundFontAddress(bank: s.bank, program: s.preset)
    }
}

// Declaration order matches the stable C identifiers in NeiroCore.h.
private protocol CoreCode: CaseIterable, Equatable where AllCases == [Self] {}
extension MIDIProfile: CoreCode {}
extension MIDIToneKind: CoreCode {}
extension MIDIResolution: CoreCode {}
extension MIDISubstitutionReason: CoreCode {}
private extension CoreCode {
    var code: UInt8 { UInt8(Self.allCases.firstIndex(of: self)!) }
    init?(code: UInt8) {
        let cases = Self.allCases
        guard Int(code) < cases.count else { return nil }
        self = cases[Int(code)]
    }
}
