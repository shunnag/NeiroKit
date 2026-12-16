// SPDX-License-Identifier: MIT
import AppKit
import NeiroKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Library: ObservableObject {
    @Published private(set) var references: [SoundFontReference] = []
    @Published private(set) var selected: UUID?
    @Published private(set) var bank: SoundFont?
    @Published private(set) var configuration = MIDIConfiguration()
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
    private let defaults: UserDefaults
    private let entriesKey = "soundFontBookmarks"
    private let selectionKey = "selectedSoundFont"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        player.volume = Float(volume)
        if let data = defaults.data(forKey: entriesKey),
           let entries = try? JSONDecoder().decode([SoundFontReference].self, from: data) {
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
                    let new = try SoundFontReference(url: url, id: existing.map { references[$0].id } ?? UUID())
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

    private func configurationKey(_ id: UUID) -> String { "midiConfiguration." + id.uuidString }

    func apply(_ settings: MIDIConfiguration, to soundFont: SoundFont) throws {
        guard let selected, bank === soundFont else {
            throw NeiroError.invalidMapping("設定を変更する音源を選択し直してください。")
        }
        try settings.validate(for: soundFont)
        let data = try JSONEncoder().encode(settings)
        stop()
        defaults.set(data, forKey: configurationKey(selected))
        configuration = settings
    }

    func remove() {
        guard let selected else { return }
        defaults.removeObject(forKey: configurationKey(selected))
        references.removeAll { $0.id == selected }
        save()
        select(references.first?.id)
    }

    func select(_ id: UUID?) {
        loadBank?.cancel()
        stop()
        bank = nil
        configuration = MIDIConfiguration()
        selected = id
        defaults.set(id?.uuidString, forKey: selectionKey)
        loading = false
        guard let ref = references.first(where: { $0.id == id }) else { return }
        loading = true
        loadBank = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                let (file, refreshed) = try await Task.detached(priority: .userInitiated) {
                    var entry = ref
                    let font = try entry.open()
                    return (font, entry)
                }.value
                guard !Task.isCancelled else { return }
                if refreshed != ref, let index = references.firstIndex(where: { $0.id == ref.id }) {
                    references[index] = refreshed
                    save()
                }
                bank = file
                if let data = defaults.data(forKey: configurationKey(ref.id)) {
                    let options = try JSONDecoder().decode(MIDIConfiguration.self, from: data)
                    try options.validate(for: file)
                    configuration = options
                }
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
        let keys: [UInt8]
        switch preset.bank {
        case 128, 127 << 7: keys = [36, 42, 38, 46]
        case 126 where preset.name.contains("SFX"), 126 << 7: keys = [36, 52, 68, 69]
        default: keys = [60, 64, 67, 72]
        }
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
        let settings = preset == nil ? configuration : MIDIConfiguration()
        previewing = preset != nil
        playback = Task {
            do {
                try Task.checkCancellation()
                try await player.play(file, soundFont: bank, preset: preset,
                                      tail: preset == nil ? songTail : 0.8, configuration: settings)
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
