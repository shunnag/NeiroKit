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
        /// Read the file into private memory now. Check your app's memory budget.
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

    public convenience init(url: URL) throws {
        try self.init(url: url, storage: .mapped)
    }

    public init(url: URL, storage: Storage) throws {
        guard url.isFileURL else { throw NeiroError.invalidSoundFont("Choose a local .sf2 file.") }
        let access = FileAccess(url)
        let bank = try access.read { local in
            var info = NeiroErrorInfo()
            let mode = storage == .copy ? NEIRO_BANK_COPY : NEIRO_BANK_MAPPED
            let handle = local.withUnsafeFileSystemRepresentation { path in
                neiro_bank_open_ex(path, mode.rawValue, &info)
            }
            guard let handle else {
                let message = withUnsafeBytes(of: info.message) {
                    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                throw NeiroError.invalidSoundFont(message)
            }
            return handle
        }
        self.storage = storage
        self.access = storage == .mapped ? access : nil
        self.handle = bank
        self.url = url
        let title = String(cString: neiro_bank_name(bank))
        name = title.isEmpty ? url.deletingPathExtension().lastPathComponent : title
        bitDepth = Int(neiro_bank_bit_depth(bank))
        presets = (0..<neiro_bank_preset_count(bank)).compactMap { index in
            var number: UInt16 = 0, program: UInt16 = 0
            guard let label = neiro_bank_preset(bank, index, &number, &program) else { return nil }
            return Preset(bank: number, program: program, name: String(cString: label))
        }
    }

    deinit {
        neiro_bank_free(handle)
    }
}
