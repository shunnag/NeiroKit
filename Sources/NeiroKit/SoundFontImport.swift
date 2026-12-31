// SPDX-License-Identifier: MIT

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
