// SPDX-License-Identifier: MIT
import Foundation

/// One preset copied from a donor bank to a slot in the receiving bank.
/// The two addresses are SF2 bank and program numbers, not MIDI messages.
public struct SoundFontImport: Hashable, Codable, Sendable {
    public let source: SoundFontAddress
    public let destination: SoundFontAddress

    public init(source: SoundFontAddress, destination: SoundFontAddress) {
        self.source = source
        self.destination = destination
    }

    /// Read "0:0=8:107, 0:0=96:107, 0:4". A bare source keeps its address.
    /// Repeated identical assignments count once. Conflicting ones fail.
    public static func parseList(_ text: String) throws -> [Self] {
        let maximum = 65_536
        let fields = text.split(separator: ",", maxSplits: maximum, omittingEmptySubsequences: false)
        guard fields.count <= maximum else {
            throw NeiroError.invalidMapping("Expected up to 65,536 SoundFont imports.")
        }
        var seen = [SoundFontAddress: SoundFontAddress]()
        var result = [Self]()
        for (i, field) in fields.enumerated() {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let source = try SoundFontAddress.parse(parts[0], at: i)
            let target = parts.count == 1 ? source : try SoundFontAddress.parse(parts[1], at: i)
            if let prior = seen.updateValue(source, forKey: target) {
                guard prior == source else {
                    throw NeiroError.invalidMapping("Conflicting sources for \(target.bank):\(target.program).")
                }
            } else {
                result.append(Self(source: source, destination: target))
            }
        }
        return result
    }
}

/// One SF2 key to use when overlaying a preset. This moves a sound without
/// transposing it. A source can be used at more than one destination.
public struct SoundFontKeyMapping: Hashable, Codable, Sendable {
    public let source: UInt8
    public let destination: UInt8

    public init(source: UInt8, destination: UInt8) {
        self.source = source
        self.destination = destination
    }

    /// Read "48=36, 49=35, 60". A single key keeps its original position.
    public static func parseList(_ text: String) throws -> [Self] {
        func key(_ field: Substring) -> UInt8? {
            let value = field.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = UInt8(value), number < 128 else { return nil }
            return number
        }
        let fields = text.split(separator: ",", maxSplits: 128, omittingEmptySubsequences: false)
        guard fields.count <= 128 else { throw NeiroError.invalidMapping("Expected up to 128 keys.") }
        var seen = [UInt8: UInt8]()
        var result = [Self]()
        for (i, field) in fields.enumerated() {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let source = key(parts[0]), let target = key(parts[parts.count - 1]) else {
                throw NeiroError.invalidMapping("Expected KEY or KEY=KEY (0-127) at entry \(i + 1).")
            }
            if let prior = seen.updateValue(source, forKey: target) {
                guard prior == source else {
                    throw NeiroError.invalidMapping("Conflicting sources for key \(target).")
                }
            } else {
                result.append(Self(source: source, destination: target))
            }
        }
        return result
    }
}
