// SPDX-License-Identifier: MIT
import AppKit
import NeiroKit
import SwiftUI
import UniformTypeIdentifiers

/// Files stay in their original locations. Forgetting one only removes its bookmark.
struct BankReference: Identifiable, Codable {
    let id: UUID
    let filename: String
    let bookmark: Data

    init(_ url: URL, id: UUID = UUID()) throws {
        self.id = id
        filename = url.lastPathComponent
        bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve() throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                       relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

@MainActor final class Library: ObservableObject {
    @Published private(set) var references: [BankReference] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var bank: SoundFont?
    @Published private(set) var song: MIDIFile?
    @Published private(set) var songName = ""
    @Published private(set) var loading = false
    @Published private(set) var loadingSong = false
    @Published private(set) var previewing = false
    @Published var error: String?
    @Published var volume = 0.65 {
        didSet { player.volume = Float(volume) }
    }
    let player = MIDIPlayer()
    let songTail: TimeInterval = 2
    private var loadBank: Task<Void, Never>?
    private var loadSong: Task<Void, Never>?
    private var playback: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let entriesKey = "soundFontBookmarks"
    private let selectionKey = "selectedSoundFont"

    init() {
        player.volume = Float(volume)
        if let data = defaults.data(forKey: entriesKey),
           let entries = try? JSONDecoder().decode([BankReference].self, from: data) {
            references = entries
            let previous = defaults.string(forKey: selectionKey)
            select(entries.first { $0.id.uuidString == previous }?.id ?? entries.first?.id)
        }
    }

    func chooseFiles(banks: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = banks
        panel.canChooseDirectories = false
        panel.allowedContentTypes = (banks ? ["sf2"] : ["mid", "midi"]).compactMap { UTType(filenameExtension: $0) }
        panel.prompt = banks ? "追加" : "開く"
        if panel.runModal() == .OK { open(panel.urls) }
    }

    func open(_ urls: [URL]) {
        var first: UUID?
        for url in urls {
            do {
                switch url.pathExtension.lowercased() {
                case "sf2":
                    let existing = references.firstIndex { (try? $0.resolve().standardizedFileURL) == url.standardizedFileURL }
                    let new = try BankReference(url, id: existing.map { references[$0].id } ?? UUID())
                    if let existing { references[existing] = new }
                    else { references.append(new) }
                    first = first ?? new.id
                case "mid", "midi": openSong(url)
                default: throw NeiroError.output("展開した .sf2 または .mid ファイルを選択してください。")
                }
            } catch { self.error = error.localizedDescription }
        }
        if let first { save(); select(first) }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(references), forKey: entriesKey)
    }

    func remove() {
        guard let selected else { return }
        references.removeAll { $0.id == selected }
        save()
        select(references.first?.id)
    }

    func select(_ id: UUID?) {
        loadBank?.cancel()
        stop()
        bank = nil
        selected = id
        defaults.set(id?.uuidString, forKey: selectionKey)
        loading = false
        guard let ref = references.first(where: { $0.id == id }) else { return }
        loading = true
        loadBank = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try SoundFont(url: ref.resolve())
                }.value
                guard !Task.isCancelled else { return }
                bank = file
            } catch {
                if !Task.isCancelled { self.error = "\(ref.filename)\n\(error.localizedDescription)" }
            }
        }
    }

    func openSong(_ url: URL) {
        loadSong?.cancel()
        stop()
        loadingSong = true
        loadSong = Task {
            defer { if !Task.isCancelled { loadingSong = false } }
            do {
                let sequence = try await Task.detached(priority: .userInitiated) {
                    try MIDIFile(contentsOf: url)
                }.value
                guard !Task.isCancelled else { return }
                song = sequence
                songName = url.lastPathComponent
            } catch {
                if !Task.isCancelled { self.error = "\(url.lastPathComponent)\n\(error.localizedDescription)" }
            }
        }
    }

    func stop() {
        playback?.cancel()
        playback = nil
        player.stop()
        previewing = false
    }

    func toggle() {
        if !previewing {
            if player.state == .paused { player.resume(); return }
            if player.state == .playing { player.pause(); return }
        }
        if let song { play(song, preset: nil) }
    }

    func audition(_ preset: SoundFont.Preset) {
        let keys: [UInt8] = preset.bank == 128 ? [36, 42, 38, 46] : [60, 64, 67, 72]
        var events: [MIDIFile.Event] = []
        for (i, key) in keys.enumerated() {
            let time = Double(i) * 0.26
            events.append(.init(time: time, bytes: [0x90, key, 105]))
            events.append(.init(time: time + 0.22, bytes: [0x80, key, 0]))
        }
        do { play(try MIDIFile(events: events, duration: 1.1), preset: preset) }
        catch { self.error = error.localizedDescription }
    }

    private func play(_ file: MIDIFile, preset: SoundFont.Preset?) {
        guard let bank else { return }
        stop()
        previewing = preset != nil
        playback = Task {
            do {
                try Task.checkCancellation()
                try await player.play(file, soundFont: bank, preset: preset, tail: preset == nil ? songTail : 0.8)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled {
                if previewing { player.stop() }
                previewing = false
            }
        }
    }
}
