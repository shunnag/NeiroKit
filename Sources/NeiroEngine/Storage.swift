// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore

struct Failure: Error {
    let code: NeiroErrorCode
    let message: String
    let rule: Int

    init(_ code: NeiroErrorCode, _ message: String, rule: Int = -1) {
        self.code = code
        self.message = message
        self.rule = rule
    }

    static func io(_ operation: String, _ number: Int32 = errno) -> Self {
        var bytes = [CChar](repeating: 0, count: 256)
        let detail = strerror_r(number, &bytes, bytes.count) == 0
            ? bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) } : "errno \(number)"
        return Self(number == ENOMEM ? NEIRO_ERROR_OUT_OF_MEMORY : NEIRO_ERROR_IO,
                    "\(operation): \(detail)")
    }

    static var noMemory: Self { Self(NEIRO_ERROR_OUT_OF_MEMORY, "Insufficient memory") }

    func report(to info: UnsafeMutablePointer<NeiroErrorInfo>?) {
        guard let info else { return }
        info.pointee.code = code
        info.pointee.rule_index = rule
        withUnsafeMutableBytes(of: &info.pointee.message) { dst in
            message.withCString { _ = strlcpy(dst.baseAddress!, $0, dst.count) }
        }
    }
}

// Only used while opening a bank or configuring a host, never by a callback.
func attempt<T>(_ info: UnsafeMutablePointer<NeiroErrorInfo>?, _ fallback: T,
                _ body: () throws -> T) -> T {
    do {
        let value = try body()
        Failure(NEIRO_OK, "").report(to: info)
        return value
    } catch let failure as Failure {
        failure.report(to: info)
    } catch {
        Failure(NEIRO_ERROR_INTERNAL, "Unexpected error").report(to: info)
    }
    return fallback
}

// Allocate stable, typed buffers at setup time. Only trivial values and
// pointers reach the realtime thread. Each C handle owns one reference to
// the storage and a synth keeps its bank alive independently of the caller.
final class Storage {
    private let parent: Storage?
    // A new successful mapping replaces the old owner's buffers atomically
    // with respect to the host's serialized configuration calls.
    var configuration: Storage?
    private var blocks: [UnsafeMutableRawPointer] = []
    private var mapping: (UnsafeMutableRawPointer, Int)?

    init(parent: Storage? = nil) { self.parent = parent }

    deinit {
        if let (address, size) = mapping { munmap(address, size) }
        for block in blocks { free(block) }
    }

    func map(_ descriptor: Int32, length: Int) throws -> UnsafeRawBufferPointer {
        guard let address = mmap(nil, length, PROT_READ, MAP_PRIVATE, descriptor, 0),
              address != MAP_FAILED else { throw Failure.io("Map SoundFont") }
        mapping = (address, length)
        return .init(start: address, count: length)
    }

    #if NEIRO_ENGINE_TESTS
    // Used only in the separate, single-threaded allocation-failure checks.
    nonisolated(unsafe) static var rejectNextAllocation = false
    #endif

    func allocate<T: BitwiseCopyable>(_ type: T.Type, count: Int) throws -> UnsafeMutablePointer<T> {
        try uninitialized(type, count: count)
    }

    // The live queue's noncopyable atomics are explicitly initialized
    // and deinitialized by the owner of the C handle.
    func uninitialized<T: ~Copyable>(_ type: T.Type, count: Int) throws -> UnsafeMutablePointer<T> {
        #if NEIRO_ENGINE_TESTS
        if Self.rejectNextAllocation {
            Self.rejectNextAllocation = false
            throw Failure.noMemory
        }
        #endif
        let (size, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<T>.stride)
        guard count > 0, !overflow, let block = malloc(size) else { throw Failure.noMemory }
        precondition(MemoryLayout<T>.alignment <= 16)
        blocks.append(block)
        return block.bindMemory(to: T.self, capacity: count)
    }

    func make<T: BitwiseCopyable>(_ count: Int, _ build: () throws -> T) throws -> UnsafeMutablePointer<T> {
        let base = try allocate(T.self, count: count)
        for i in 0..<count { (base + i).initialize(to: try build()) }
        return base
    }

    func buffer<T: BitwiseCopyable>(repeating value: T, count: Int) throws -> UnsafeMutableBufferPointer<T> {
        let base = try allocate(T.self, count: count)
        base.initialize(repeating: value, count: count)
        return .init(start: base, count: count)
    }

    func copy<T: BitwiseCopyable>(_ values: UnsafeBufferPointer<T>) throws -> UnsafeBufferPointer<T> {
        guard !values.isEmpty else { return .init(start: nil, count: 0) }
        let base = try allocate(T.self, count: values.count)
        base.initialize(from: values.baseAddress!, count: values.count)
        return .init(start: base, count: values.count)
    }

    func copy<T: BitwiseCopyable>(_ values: [T]) throws -> UnsafeBufferPointer<T> {
        try values.withUnsafeBufferPointer { try copy($0) }
    }

    func handle<T: BitwiseCopyable>(_ value: T) throws -> OpaquePointer {
        let base = try allocate(T.self, count: 1)
        base.initialize(to: value)
        _ = Unmanaged.passRetained(self)
        return OpaquePointer(base)
    }
}
