// SPDX-License-Identifier: MIT

// SC-88Pro pp. 99 and 200. A user EFX holds the two source bytes and
// the 20 parameter values, independently of the working insertion patch.
struct GSUserEffect: BitwiseCopyable, Equatable {
    var bytes = SIMD32<UInt8>(repeating: 128)

    var code: UInt16? {
        if bytes[0] == 128 || bytes[1] == 128 { return nil }
        return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
    }

    var valid: Bool {
        guard let code else { return bytes[0] == 128 && bytes[1] == 128 }
        let spec = GSProgram(code)
        guard spec.supported else { return false }
        for field in 3...0x16 where bytes[field] != 128 && !spec.valid(field, Int(bytes[field])) {
            return false
        }
        return true
    }

    mutating func select(_ msb: Int, _ lsb: Int) -> Bool {
        let next = UInt16(msb << 8 | lsb)
        let spec = GSProgram(next)
        guard spec.supported else { return false }
        if let code, code != next {
            // A different algorithm has different parameter meanings.
            bytes = .init(repeating: 128)
        }
        bytes[0] = UInt8(msb)
        bytes[1] = UInt8(lsb)
        // Parameters can precede the source. Only keep defined values.
        for field in 3...0x16 where !spec.valid(field, Int(bytes[field])) { bytes[field] = 128 }
        return true
    }
}

struct GSUserEffects: BitwiseCopyable {
    private let patches: UnsafeMutablePointer<GSUserEffect>
    private(set) var edited = false

    init(_ storage: Storage) throws {
        patches = try storage.buffer(repeating: GSUserEffect(), count: 64).baseAddress!
    }

    subscript(_ slot: Int) -> GSUserEffect {
        get { patches[slot] }
        set {
            patches[slot] = newValue
            if newValue != GSUserEffect() { edited = true }
        }
    }

    mutating func reset() {
        if !edited { return }
        patches.update(repeating: GSUserEffect(), count: 64)
        edited = false
    }

    mutating func copy(from other: GSUserEffects) {
        if edited || other.edited { patches.update(from: other.patches, count: 64) }
        edited = other.edited
    }

    mutating func receive(_ field: Int, _ slot: Int, _ data: Payload) {
        guard slot < 64 else { return }
        var patch = self[slot]
        if field == 0 {
            guard data.count == 2, patch.select(data[0], data[1]) else { return }
        } else {
            guard (3...0x16).contains(field), data.count == 1 else { return }
            if let code = patch.code, !GSProgram(code).valid(field, data[0]) { return }
            patch.bytes[field] = UInt8(data[0])
        }
        self[slot] = patch
    }
}
