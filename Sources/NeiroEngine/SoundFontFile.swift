// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

@inline(__always)
func validate(_ valid: Bool, _ message: @autoclosure () -> String) throws {
    if !valid { throw Failure(NEIRO_ERROR_CORRUPT, message()) }
}

// All Apple targets are little endian. RIFF only guarantees word alignment.
// Each chunk is bounded by its parent, each SF2 table by its record count.
struct Chunk {
    let bytes: UnsafeRawBufferPointer
    var size: Int { bytes.count }

    func u16(_ offset: Int) -> Int {
        Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    func u32(_ offset: Int) -> Int {
        Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    func matches(_ tag: StaticString, at offset: Int = 0) -> Bool {
        guard tag.utf8CodeUnitCount <= size - offset else { return false }
        return memcmp(bytes.baseAddress! + offset, tag.utf8Start, tag.utf8CodeUnitCount) == 0
    }

    func slice(_ offset: Int, _ length: Int) -> Chunk {
        Chunk(bytes: .init(rebasing: bytes[offset..<(offset + length)]))
    }

    func child(_ tag: StaticString, list: StaticString? = nil) throws -> Chunk {
        var pos = 0
        while pos < size {
            try validate(size - pos >= 8, "Truncated RIFF header")
            let length = u32(pos + 4)
            let start = pos + 8
            try validate(length <= size - start, "RIFF chunk extends beyond its parent")
            if matches(tag, at: pos) {
                guard let list else { return slice(start, length) }
                if length >= 4 && matches(list, at: start) {
                    return slice(start + 4, length - 4)
                }
            }
            pos = start + length + (length & 1)
        }
        return Chunk(bytes: .init(start: nil, count: 0))
    }

    func records(_ stride: Int) throws -> Int {
        try validate(size >= stride && size % stride == 0 && size / stride <= 65_537, "Invalid SF2 table size")
        return size / stride
    }

    // Keep label bytes intact, including names encoded in a legacy code page.
    func label(in storage: Storage, limit: Int = 20) throws -> UnsafePointer<CChar> {
        let end = min(limit, size)
        var length = 0
        while length < end && bytes[length] != 0 { length += 1 }
        while length > 0 && bytes[length - 1] == 32 { length -= 1 }
        let name = try storage.allocate(CChar.self, count: length + 1)
        if length > 0 { memcpy(name, bytes.baseAddress!, length) }
        name[length] = 0
        return UnsafePointer(name)
    }

    // Check the prefix before a potentially large copy, then validate the
    // completed copy or mapping again in case a file provider changed it.
    func validateHeader(length: Int) throws {
        if matches("OggS") || matches("PK\u{3}\u{4}") ||
            (size >= 6 && u32(0) == 0xafbc_7a37 && u16(4) == 0x1c27) ||
            (size >= 2 && u16(0) == 0x8b1f) {
            throw Failure(NEIRO_ERROR_UNSUPPORTED, "Extract the SoundFont or supply an uncompressed SF2")
        }
        if (size >= 4 && !matches("RIFF")) || (size >= 12 && !matches("sfbk", at: 8)) {
            throw Failure(NEIRO_ERROR_NOT_SF2, "Expected a RIFF SoundFont bank (sfbk)")
        }
        try validate(size >= 12, "Truncated SoundFont header")
        try validate(length <= Int(UInt32.max) + 8, "SoundFont exceeds RIFF size")
        try validate(u32(4) >= 4 && u32(4) <= length - 8, "Truncated SoundFont")
    }
}

extension Storage {
    private func read(_ fd: Int32, into bytes: UnsafeMutableRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let n = pread(fd, bytes + offset, min(count - offset, 1 << 20), off_t(offset))
            if n < 0 && errno == EINTR { continue }
            if n < 0 { throw Failure.io("Read SoundFont") }
            try validate(n > 0, "SoundFont was truncated during reading")
            offset += n
        }
    }

    func load(_ fd: Int32, mode: UInt32) throws -> OpaquePointer {
        guard fd >= 0, mode <= NEIRO_BANK_COPY.rawValue else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Invalid file descriptor or storage mode")
        }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw Failure.io("Inspect SoundFont") }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= 0 else {
            throw Failure(NEIRO_ERROR_IO, "Expected a regular file")
        }
        let length = Int(metadata.st_size)
        var prefix = SIMD16<UInt8>()
        try withUnsafeMutableBytes(of: &prefix) { buffer in
            let n = min(length, 12)
            try read(fd, into: buffer.baseAddress!, count: n)
            try Chunk(bytes: .init(start: buffer.baseAddress, count: n)).validateHeader(length: length)
        }
        let bytes: UnsafeRawBufferPointer
        if mode == NEIRO_BANK_COPY.rawValue {
            let copy = try allocate(UInt8.self, count: length)
            try read(fd, into: copy, count: length)
            bytes = .init(start: copy, count: length)
        } else {
            bytes = try map(fd, length: length)
        }
        return try parse(Chunk(bytes: bytes))
    }
}

@_cdecl("neiro_bank_open")
public func openBank(_ path: UnsafePointer<CChar>?, _ error: UnsafeMutablePointer<CChar>?,
                     _ capacity: Int) -> OpaquePointer? {
    var report = NeiroErrorInfo()
    let bank = openBankPath(path, NEIRO_BANK_MAPPED.rawValue, &report)
    if let error, capacity > 0 {
        withUnsafeBytes(of: report.message) { src in
            _ = strlcpy(error, src.baseAddress!, capacity)
        }
    }
    return bank
}

@_cdecl("neiro_bank_open_ex")
public func openBankPath(_ path: UnsafePointer<CChar>?, _ mode: UInt32,
                         _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        guard let path, path.pointee != 0, mode <= NEIRO_BANK_COPY.rawValue else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Invalid SoundFont path or storage mode")
        }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.io("Open SoundFont") }
        defer { close(fd) }
        return try Storage().load(fd, mode: mode)
    }
}

@_cdecl("neiro_bank_open_fd")
public func openBankDescriptor(_ fd: Int32, _ mode: UInt32,
                               _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) { try Storage().load(fd, mode: mode) }
}

@_cdecl("neiro_bank_open_memory")
public func openBankMemory(_ data: UnsafeRawPointer?, _ length: Int,
                           _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        guard let data else { throw Failure(NEIRO_ERROR_ARGUMENT, "Missing SoundFont data") }
        try validate(length >= 0, "SoundFont exceeds RIFF size")
        try Chunk(bytes: .init(start: data, count: min(12, length))).validateHeader(length: length)
        let storage = Storage()
        let copy = try storage.allocate(UInt8.self, count: length)
        memcpy(copy, data, length)
        return try storage.parse(Chunk(bytes: .init(start: copy, count: length)))
    }
}
