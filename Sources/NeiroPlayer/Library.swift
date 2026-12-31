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
    typealias Imports = [SoundFontAddress: UUID]
    enum Overlay: Codable, Hashable, Sendable {
        case ranges
        case keys([SoundFontKeyMapping])
    }

    struct ImportSource: Codable, Equatable, Sendable {
        let id: UUID
        let address: SoundFontAddress
        var overlay: Overlay? = nil
        var copyStandardKit: Bool? = nil
    }

    // Use a distinct envelope. A player that predates overlays must not
    // reopen these as whole-preset replacements and discard other layers.
    private struct OverlayPlan: Codable {
        let assignments: Assignments
    }

    // A preset has only one owner at a destination, while an instrument
    // from a single donor can occupy several slots in the combined bank.
    typealias Assignments = [SoundFontAddress: ImportSource]
    @Published private(set) var assignments: Assignments = [:] {
        didSet { imports = assignments.mapValues(\.id) }
    }
    private(set) var imports: Imports = [:]
    private(set) var original: SoundFont?
    var importsPending: Bool { !assignments.isEmpty && bank === original }
    var activeImports: Imports { importsPending ? [:] : imports }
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

    private func importsKey(_ id: UUID) -> String { "soundFontImports." + id.uuidString }

    private func refresh(_ entries: [SoundFontReference]) {
        var changed = false
        for entry in entries {
            if let i = references.firstIndex(where: { $0.id == entry.id }), references[i] != entry {
                references[i] = entry
                changed = true
            }
        }
        if changed { save() }
    }

    // Read the selected files themselves. Never recursively import another
    // library entry's own additions, even when two entries refer to each other.
    private func combine(_ original: SoundFont, _ requested: Assignments) async throws -> SoundFont {
        guard !requested.isEmpty else { return original }
        let ids = Set(requested.values.map(\.id))
        let sources = references.filter { $0.id != selected && ids.contains($0.id) }
        guard sources.count == ids.count else {
            throw NeiroError.output("追加元の音源が見つかりません。「音色の組み合わせ」で選び直してください。")
        }
        let job = Task.detached(priority: .userInitiated) {
            var result = original
            // Fill only explicitly selected, previously empty drum slots.
            // Use the original standard kit even if it also has a donor.
            let standard = SoundFontAddress(bank: 128, program: 0)
            let seeds = requested.filter { $0.value.copyStandardKit == true }
            let installed = Set(seeds.isEmpty ? [] : original.presets.compactMap { $0.bank == 128 ? $0.program : nil })
            var copies: [SoundFontImport] = []
            for (slot, source) in seeds {
                guard source.overlay != nil, slot.bank == 128, slot != standard,
                      !installed.contains(slot.program),
                      original.hasRegion(at: standard) else {
                    throw NeiroError.output("標準キットを複製できません。元の音源に 128:0 があり、適用先が空いているか確認してください。")
                }
                copies.append(.init(source: standard, destination: slot))
            }
            if !copies.isEmpty {
                try Task.checkCancellation()
                result = try original.importing(presets: copies, from: original)
            }
            var updated: [SoundFontReference] = []
            for var entry in sources {
                try Task.checkCancellation()
                var groups: [Overlay?: [SoundFontImport]] = [:]
                for (target, source) in requested where source.id == entry.id {
                    groups[source.overlay, default: []].append(.init(source: source.address, destination: target))
                }
                do {
                    let other = try entry.open()
                    for (mode, needed) in groups {
                        try Task.checkCancellation()
                        switch mode {
                        case nil:
                            result = try result.importing(presets: needed, from: other)
                        case .ranges:
                            result = try result.overlaying(presets: needed, from: other)
                        case .keys(let keys):
                            result = try result.overlaying(presets: needed, from: other, keys: keys)
                        }
                    }
                    updated.append(entry)
                } catch {
                    throw NeiroError.output("\(entry.filename) から音色を追加できません。\n\(error.localizedDescription)")
                }
            }
            return (result, updated)
        }
        let (result, entries) = try await withTaskCancellationHandler {
            try await job.value
        } onCancel: { job.cancel() }
        try Task.checkCancellation()
        refresh(entries)
        return result
    }

    private static func direct(_ ids: Imports) -> Assignments {
        Dictionary(uniqueKeysWithValues: ids.map { ($0.key, ImportSource(id: $0.value, address: $0.key)) })
    }

    private func loadAssignments(_ data: Data) throws -> Assignments {
        let decoder = JSONDecoder()
        if let ids = try? decoder.decode(Imports.self, from: data) { return Self.direct(ids) }
        if let plan = try? decoder.decode(OverlayPlan.self, from: data) { return plan.assignments }
        return try decoder.decode(Assignments.self, from: data)
    }

    func applyImports(_ requested: Imports, to expected: SoundFont) async throws {
        try await applyAssignments(Self.direct(requested), to: expected)
    }

    func applyAssignments(_ requested: Assignments, to expected: SoundFont) async throws {
        guard let selected, let original, bank === expected, !loading else {
            throw NeiroError.output("変更する音源を選択し直してください。")
        }
        let result = try await combine(original, requested)
        try Task.checkCancellation()
        guard self.selected == selected, bank === expected, !loading else {
            throw NeiroError.output("音源が変わったため、変更を保存しませんでした。")
        }
        // A missing donor may have prevented restoration of its mapping.
        // Never erase a saved target that still needs a donor to play.
        var settings = configuration
        if let data = defaults.data(forKey: configurationKey(selected)),
           let saved = try? JSONDecoder().decode(MIDIConfiguration.self, from: data) {
            settings = saved
        }
        do {
            try settings.validate(for: result)
        } catch {
            throw NeiroError.invalidMapping(
                "MIDI 音色設定の割り当てを変更してから、もう一度お試しください。\n" + error.localizedDescription)
        }
        // Continue writing the original record for same-address imports.
        let encoder = JSONEncoder()
        let data: Data
        if requested.values.contains(where: { $0.overlay != nil }) {
            data = try encoder.encode(OverlayPlan(assignments: requested))
        } else if requested.allSatisfy({ $0.key == $0.value.address }) {
            data = try encoder.encode(requested.mapValues(\.id))
        } else {
            data = try encoder.encode(requested)
        }
        stop()
        if requested.isEmpty { defaults.removeObject(forKey: importsKey(selected)) }
        else { defaults.set(data, forKey: importsKey(selected)) }
        assignments = requested
        configuration = settings
        bank = result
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
        defaults.removeObject(forKey: importsKey(selected))
        references.removeAll { $0.id == selected }
        save()
        select(references.first?.id)
    }

    func select(_ id: UUID?) {
        loadBank?.cancel()
        stop()
        bank = nil
        original = nil
        assignments = [:]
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
                refresh([refreshed])
                original = file
                var resolved = file
                if let data = defaults.data(forKey: importsKey(ref.id)) {
                    let requested = try loadAssignments(data)
                    assignments = requested
                    let combined = try await combine(file, requested)
                    guard !Task.isCancelled else { return }
                    resolved = combined
                }
                bank = resolved
                if let data = defaults.data(forKey: configurationKey(ref.id)) {
                    let options = try JSONDecoder().decode(MIDIConfiguration.self, from: data)
                    try options.validate(for: resolved)
                    configuration = options
                }
            } catch {
                if !Task.isCancelled {
                    if bank == nil {
                        bank = original
                        if let original, let data = defaults.data(forKey: configurationKey(ref.id)),
                           let saved = try? JSONDecoder().decode(MIDIConfiguration.self, from: data),
                           (try? saved.validate(for: original)) != nil {
                            configuration = saved
                        }
                    }
                    self.error = "\(ref.filename)\n\(error.localizedDescription)"
                }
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
        player.pausesOnOutputChange = preset == nil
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
