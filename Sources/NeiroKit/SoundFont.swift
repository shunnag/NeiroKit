// SPDX-License-Identifier: MIT
import Foundation
internal import NeiroCore

public enum NeiroError: Error, LocalizedError, Sendable {
    case invalidSoundFont(String)
    case invalidConfiguration
    case invalidMapping(String)
    case invalidMIDI(String)
    case output(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSoundFont(let detail): "SoundFont: \(detail)"
        case .invalidMapping(let detail): "MIDI map: \(detail)"
        case .invalidConfiguration: "Expected 8,000–384,000 Hz and 1–1,024 voices."
        case .invalidMIDI(let detail): "MIDI: \(detail)"
        case .output(let detail): "Audio: \(detail)"
        }
    }
}

/// An immutable, shareable SF2 bank. Keep a mapped file unchanged while any
/// synth uses the bank. A copied bank needs its source only while opening.
public final class SoundFont: @unchecked Sendable {
    public enum Storage: Sendable {
        /// Read samples on demand. Suitable for large, stable files.
        case mapped
        /// Independent storage, either a file copy or selected decoded presets.
        case copy
    }

    public struct Preset: Equatable, Sendable {
        public let bank: UInt16
        public let program: UInt16
        public let name: String
    }

    public let url: URL
    public let storage: Storage
    public let name: String
    public let bitDepth: Int
    public let presets: [Preset]
    let handle: OpaquePointer
    private let access: FileAccess?

    // The original designated initializer is also called by already-linked
    // Swift clients. Delegating to a convenience initializer would drop its ABI.
    public init(url: URL) throws {
        self.url = url
        storage = .mapped
        (handle, access, name, bitDepth, presets) = try Self.load(url, storage: .mapped)
    }

    public init(url: URL, storage: Storage) throws {
        self.url = url
        self.storage = storage
        (handle, access, name, bitDepth, presets) = try Self.load(url, storage: storage)
    }

    /// Zero when the bank still depends on the original SF2 sample pool.
    public var preparedSampleBytes: Int { neiro_bank_prepared_bytes(handle) }

    /// All retained Float32 PCM, including presets imported into a file bank.
    /// This excludes the original SF2 bytes and metadata.
    public var decodedSampleBytes: Int { neiro_bank_decoded_bytes(handle) }

    /// Add or replace only the selected bank/program pairs. The original bank
    /// is retained. The donor may go away as soon as this returns. Layout hints
    /// are recalculated from the visible presets, so import before subsetting.
    ///
    /// The limit counts all retained decoded PCM, including earlier imports.
    /// A file-backed result still needs preparing before live playback.
    /// Run on a loading thread. This never writes to either file.
    public func importing(_ addresses: [SoundFontAddress], from donor: SoundFont,
                          maximumSampleBytes: Int = 64 * 1024 * 1024) throws -> SoundFont {
        guard (1...65_536).contains(addresses.count), maximumSampleBytes > 0 else {
            throw NeiroError.invalidSoundFont("Expected 1-65536 presets and a positive PCM byte limit.")
        }
        var info = NeiroErrorInfo()
        let selected = addresses.map { NeiroPresetAddress(bank: $0.bank, program: $0.program) }
        let result = withExtendedLifetime(donor) {
            selected.withUnsafeBufferPointer {
                neiro_bank_import_presets(handle, donor.handle, $0.baseAddress, $0.count, maximumSampleBytes, &info)
            }
        }
        guard let result else { throw NeiroError.invalidSoundFont(Self.message(info)) }
        return SoundFont(source: self, bank: result, retainsSource: true)
    }

    /// Import donor presets at explicit zero-based SF2 addresses. The base
    /// is replaced only at the destinations. Several destinations can share
    /// one source, including its decoded samples. Conflicting inputs for
    /// the same destination are rejected. Run before preparing for playback.
    /// The byte limit includes retained PCM from all earlier imports.
    public func importing(presets: [SoundFontImport], from donor: SoundFont,
                          maximumSampleBytes: Int = 64 * 1024 * 1024) throws -> SoundFont {
        guard (1...65_536).contains(presets.count), maximumSampleBytes > 0 else {
            throw NeiroError.invalidSoundFont("Expected 1-65536 imports and a positive PCM byte limit.")
        }
        if presets.allSatisfy({ $0.source == $0.destination }) {
            return try importing(presets.map(\.source), from: donor, maximumSampleBytes: maximumSampleBytes)
        }
        return try applying(presets, from: donor) { list, info in
            neiro_bank_import_mapped_presets(handle, donor.handle, list.baseAddress, list.count,
                                             maximumSampleBytes, &info)
        }
    }

    /// Use the donor only where it has matching SF2 regions. Existing slots
    /// keep their names and all layers outside the donor's key/velocity ranges.
    /// Omit keys for the full ranges. Otherwise each selected preset must cover
    /// every named source. Moved samples keep their original pitch.
    ///
    /// Run on a loading thread before preparing for playback. Only selected
    /// donor samples are decoded. The limit includes earlier retained PCM.
    public func overlaying(presets: [SoundFontImport], from donor: SoundFont,
                           keys: [SoundFontKeyMapping]? = nil,
                           maximumSampleBytes: Int = 64 * 1024 * 1024) throws -> SoundFont {
        guard (1...65_536).contains(presets.count), maximumSampleBytes > 0 else {
            throw NeiroError.invalidSoundFont("Expected 1-65536 imports and a positive PCM byte limit.")
        }
        if let keys, !(1...128).contains(keys.count) {
            throw NeiroError.invalidMapping("Expected 1-128 key mappings.")
        }
        let mappings = keys?.map { NeiroKeyMapping(source: $0.source, destination: $0.destination) } ?? []
        return try applying(presets, from: donor) { list, info in
            mappings.withUnsafeBufferPointer {
                neiro_bank_overlay_presets(handle, donor.handle, list.baseAddress, list.count,
                                           $0.isEmpty ? nil : $0.baseAddress, $0.count, maximumSampleBytes, &info)
            }
        }
    }

    private func applying(_ presets: [SoundFontImport], from donor: SoundFont,
                          _ operation: (UnsafeBufferPointer<NeiroPresetImport>, inout NeiroErrorInfo) -> OpaquePointer?) throws -> SoundFont {
        func address(_ a: SoundFontAddress) -> NeiroPresetAddress {
            NeiroPresetAddress(bank: a.bank, program: a.program)
        }
        let list = presets.map { NeiroPresetImport(source: address($0.source), destination: address($0.destination)) }
        var info = NeiroErrorInfo()
        let result = withExtendedLifetime(donor) {
            list.withUnsafeBufferPointer { operation($0, &info) }
        }
        guard let result else { throw NeiroError.invalidSoundFont(Self.message(info)) }
        return SoundFont(source: self, bank: result, retainsSource: true)
    }

    /// Returns the presets needed to replay a file with this configuration.
    /// Includes initial selections, rule targets, program changes, SysEx and
    /// per-note substitutions. Run this scan on a loading thread.
    public func requiredPresets(for file: MIDIFile, configuration: MIDIConfiguration = .init()) throws
        -> [SoundFontAddress] {
        let scanner = try Synthesizer(soundFont: self, polyphony: 1, configuration: configuration)
        var marks = [UInt8](repeating: 0, count: presets.count)
        try marks.withUnsafeMutableBufferPointer { try scanner.scanPresets(file, $0) }
        return presets.indices.compactMap { i in
            guard marks[i] != 0 else { return nil }
            return SoundFontAddress(bank: presets[i].bank, program: presets[i].program)
        }
    }

    /// Prepare for the specific file and configuration. Add any further
    /// presets for live input via requiredPresets(for:configuration:).
    public func preparing(for file: MIDIFile, configuration: MIDIConfiguration = .init(),
                          maximumSampleBytes: Int = 64 * 1024 * 1024) throws -> SoundFont {
        let selected = try requiredPresets(for: file, configuration: configuration)
        return try preparing(selected, maximumSampleBytes: maximumSampleBytes)
    }

    /// Exact size of the Float32 PCM pool that preparing these presets would
    /// create. Shared sample ranges count once. Excludes the current bank,
    /// metadata and synth memory. Run on a loading thread. This allocates
    /// temporary metadata without decoding samples or reserving the pool.
    public func requiredSampleBytes(for addresses: [SoundFontAddress]) throws -> Int {
        guard (1...65_536).contains(addresses.count) else {
            throw NeiroError.invalidSoundFont("Expected 1-65536 presets.")
        }
        var info = NeiroErrorInfo()
        let selected = addresses.map { NeiroPresetAddress(bank: $0.bank, program: $0.program) }
        let bytes = selected.withUnsafeBufferPointer {
            neiro_bank_required_sample_bytes(handle, $0.baseAddress, $0.count, &info)
        }
        guard bytes > 0 else { throw NeiroError.invalidSoundFont(Self.message(info)) }
        return bytes
    }

    /// Decode just these presets into an independent in-memory bank. Overlapping
    /// samples are stored once. The limit excludes metadata and synth state.
    /// This synchronous operation belongs on a loading thread, before playback.
    public func preparing(_ addresses: [SoundFontAddress],
                          maximumSampleBytes: Int = 64 * 1024 * 1024) throws -> SoundFont {
        guard (1...65_536).contains(addresses.count), maximumSampleBytes > 0 else {
            throw NeiroError.invalidSoundFont("Expected 1-65536 presets and a positive PCM byte limit.")
        }
        var info = NeiroErrorInfo()
        let selected = addresses.map { NeiroPresetAddress(bank: $0.bank, program: $0.program) }
        let result = selected.withUnsafeBufferPointer {
            neiro_bank_prepare(handle, $0.baseAddress, $0.count, maximumSampleBytes, &info)
        }
        guard let result else { throw NeiroError.invalidSoundFont(Self.message(info)) }
        return SoundFont(source: self, bank: result, retainsSource: false)
    }

    private init(source: SoundFont, bank: OpaquePointer, retainsSource: Bool) {
        handle = bank
        url = source.url
        name = source.name
        bitDepth = Int(neiro_bank_bit_depth(bank))
        storage = retainsSource ? source.storage : .copy
        access = retainsSource ? source.access : nil
        presets = Self.presets(in: bank)
    }

    static func message(_ info: NeiroErrorInfo) -> String {
        withUnsafeBytes(of: info.message) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func load(_ url: URL, storage: Storage) throws
        -> (OpaquePointer, FileAccess?, String, Int, [Preset]) {
        guard url.isFileURL else { throw NeiroError.invalidSoundFont("Choose a local .sf2 file.") }
        let access = FileAccess(url)
        let bank = try access.read { local in
            var info = NeiroErrorInfo()
            let mode = storage == .copy ? NEIRO_BANK_COPY : NEIRO_BANK_MAPPED
            let handle = local.withUnsafeFileSystemRepresentation { path in
                neiro_bank_open_ex(path, mode.rawValue, &info)
            }
            guard let handle else { throw NeiroError.invalidSoundFont(Self.message(info)) }
            return handle
        }
        let title = String(cString: neiro_bank_name(bank))
        let name = title.isEmpty ? url.deletingPathExtension().lastPathComponent : title
        let depth = Int(neiro_bank_bit_depth(bank))
        return (bank, storage == .mapped ? access : nil, name, depth, presets(in: bank))
    }

    private static func presets(in bank: OpaquePointer) -> [Preset] {
        (0..<neiro_bank_preset_count(bank)).compactMap { index in
            var number: UInt16 = 0, program: UInt16 = 0
            guard let label = neiro_bank_preset(bank, index, &number, &program) else { return nil }
            return Preset(bank: number, program: program, name: String(cString: label))
        }
    }

    deinit {
        neiro_bank_free(handle)
    }
}

/// Availability of General MIDI addresses in the SF2 itself. A matching
/// region does not guarantee audible samples or correct instrument names.
public struct GeneralMIDICoverage: Sendable, Equatable {
    public let missingPrograms: [UInt8]
    public let missingPercussionKeys: [UInt8]
    public var programCount: Int { 128 - missingPrograms.count }
    public var percussionKeyCount: Int { 47 - missingPercussionKeys.count }
}

extension SoundFont {
    /// Tests the exact preset, ignoring MIDI mappings and fallback.
    /// Omit key or velocity to allow any valid value. Velocity zero is
    /// Note Off, so it never selects a region.
    public func hasRegion(at address: SoundFontAddress, key: UInt8? = nil, velocity: UInt8? = nil) -> Bool {
        neiro_bank_has_region(handle, address.bank, address.program,
                              key.map(Int32.init) ?? -1, velocity.map(Int32.init) ?? -1) != 0
    }

    /// Inspect bank 0 and the standard drum kit at 128:0 before playback.
    /// Includes regions matching at least one nonzero Note On velocity.
    public var generalMIDICoverage: GeneralMIDICoverage {
        let drum = SoundFontAddress(bank: 128, program: 0)
        return GeneralMIDICoverage(
            missingPrograms: (UInt8(0)...127).filter { !hasRegion(at: .init(bank: 0, program: UInt16($0))) },
            missingPercussionKeys: (UInt8(35)...81).filter { !hasRegion(at: drum, key: $0) })
    }
}
