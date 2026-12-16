// SPDX-License-Identifier: MIT
import Foundation

/// Owns exactly one successful access request. A mapped bank retains this
/// object until its last synth is done, even after the initial read finishes.
final class FileAccess {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }

    /// Local files in the app container need no coordination. For a picker URL
    /// let the provider supply its local file before parsing or memory mapping.
    func read<T>(_ body: (URL) throws -> T) throws -> T {
        guard scoped else { return try body(url) }
        var failure: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { local in
            result = Result { try body(local) }
        }
        guard let result else {
            if let failure { throw failure }
            throw CocoaError(.fileReadUnknown)
        }
        return try result.get()
    }
}
