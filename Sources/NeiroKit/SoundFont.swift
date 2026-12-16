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

/// An immutable, shareable bank backed by an external SF2 file.
/// The file must remain unchanged for the lifetime of the bank and its synths.
public final class SoundFont: @unchecked Sendable {
    public struct Preset: Equatable, Sendable {
        public let bank: UInt16
        public let program: UInt16
        public let name: String
    }

    public let url: URL
    public let name: String
    public let bitDepth: Int
    public let presets: [Preset]
    let handle: OpaquePointer
    private let access: FileAccess

    public init(url: URL) throws {
        guard url.isFileURL else { throw NeiroError.invalidSoundFont("Choose a local .sf2 file.") }
        let access = FileAccess(url)
        let bank = try access.read { local in
            var message = [CChar](repeating: 0, count: 512)
            let handle = local.withUnsafeFileSystemRepresentation { path in
                neiro_bank_open(path, &message, 512)
            }
            guard let handle else {
                throw NeiroError.invalidSoundFont(message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            }
            return handle
        }
        self.access = access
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
