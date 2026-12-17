// SPDX-License-Identifier: MIT
import Foundation

/// A serializable reference to a user-selected SF2 file, with no samples inside.
/// Keep these references in the app's local settings, outside shared documents.
public struct SoundFontReference: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let filename: String
    private let bookmark: Data
    private let securityScoped: Bool

    /// On sandboxed macOS pass securityScoped: true for app-scoped, read-only
    /// bookmarks. On iOS the picker URL provides its scope automatically.
    public init(url: URL, id: UUID = UUID(), securityScoped: Bool = false) throws {
        guard url.isFileURL else { throw NeiroError.invalidSoundFont("Choose a local .sf2 file.") }
        self.id = id
        self.filename = url.lastPathComponent
        self.securityScoped = securityScoped
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = securityScoped
            ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : []
        #else
        let options: URL.BookmarkCreationOptions = .minimalBookmark
        #endif
        bookmark = try withExtendedLifetime(FileAccess(url)) {
            try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    private func resolve(stale: inout Bool) throws -> URL {
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing]
        #if os(macOS)
        if securityScoped { options.insert(.withSecurityScope) }
        #endif
        return try URL(resolvingBookmarkData: bookmark, options: options,
                       relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    /// Resolves without prompting or starting access. Use open() to read a bank.
    public func resolve() throws -> URL {
        var stale = false
        return try resolve(stale: &stale)
    }

    /// Opens the mapped bank and refreshes a stale bookmark, preserving the ID.
    /// Persist this value again if it changed after opening.
    public mutating func open() throws -> SoundFont {
        try open(storage: .mapped)
    }

    /// Uses the requested storage policy for this open only.
    public mutating func open(storage: SoundFont.Storage) throws -> SoundFont {
        var stale = false
        let url = try resolve(stale: &stale)
        let font = try SoundFont(url: url, storage: storage)
        if stale || url.lastPathComponent != filename {
            self = try SoundFontReference(url: url, id: id, securityScoped: securityScoped)
        }
        return font
    }
}
