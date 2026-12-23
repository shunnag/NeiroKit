// SPDX-License-Identifier: MIT
import NeiroKit
import NeiroLiveExample
import SwiftUI

@main
struct NeiroPlayerApp: App {
    @StateObject private var library = Library()

    var body: some Scene {
        Window("NeiroPlayer", id: "player") {
            PlayerView(library: library)
                .frame(minWidth: 760, minHeight: 480)
                .onOpenURL { library.open([$0]) }
                .onDisappear { library.stop() }
        }
        .defaultSize(width: 880, height: 570)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("MIDI ファイルを開く…") { library.chooseFiles(banks: false) }
                    .keyboardShortcut("o")
                Button("SoundFont を追加…") { library.chooseFiles(banks: true) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}

private struct PlayerView: View {
    @ObservedObject var library: Library
    @State private var dropping = false
    @State private var showSettings = false
    @State private var showImports = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: Binding(get: { library.selected }, set: { if let id = $0 { library.select(id) } })) {
                    Section("SoundFonts") {
                        ForEach(library.references) { entry in
                            Label(entry.filename, systemImage: "pianokeys")
                                .lineLimit(1).truncationMode(.middle)
                                .tag(entry.id).help(entry.filename)
                        }
                    }
                }
                .listStyle(.sidebar)
                Divider()
                HStack(spacing: 14) {
                    Button { library.chooseFiles(banks: true) } label: { Image(systemName: "plus") }
                        .help("SoundFont を追加")
                    Button { library.remove() } label: { Image(systemName: "minus") }
                        .disabled(library.selected == nil)
                        .help("一覧から外す（ファイルは残ります）")
                    Spacer()
                    Text("\(library.references.count) 件").foregroundStyle(.secondary).font(.caption)
                }
                .buttonStyle(.borderless)
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 216, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if library.loading {
                    ProgressView("音色を読み込み中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let bank = library.bank {
                    if library.importsPending {
                        HStack {
                            Label("追加音色を読み込めなかったため、元の音源のみ使用中です。", systemImage: "exclamationmark.triangle")
                            Spacer()
                            Button("組み合わせを確認…") { showImports = true }
                        }
                        .font(.callout)
                        .padding(.horizontal, 18).padding(.top, 12)
                    }
                    Presets(bank: bank, imports: library.activeImports, audition: library.audition, stop: library.stop)
                        .id(ObjectIdentifier(bank))
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "pianokeys").font(.system(size: 52, weight: .light))
                            .foregroundStyle(Color.accentColor)
                        Text("SoundFont を選択").font(.title2.bold())
                        Text("お手持ちの .sf2 を追加すると、音色の試聴と MIDI 再生ができます。")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Button("SoundFont を追加…") { library.chooseFiles(banks: true) }
                            .controlSize(.large).buttonStyle(.borderedProminent)
                        Text("ファイルは元の場所に保存されたままです。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                Transport(library: library, player: library.player)
            }
            .toolbar {
                Button { showImports = true } label: {
                    Label("音色の組み合わせ", systemImage: "square.stack.3d.up")
                }
                .disabled(library.bank == nil || library.loading)
                .help("ほかの SF2 から選んだ音色を使用")
                Button { showSettings = true } label: {
                    Label(library.configuration.profile.title, systemImage: "slider.horizontal.3")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(library.bank == nil)
                .help("MIDI 音色設定（音源ごとに保存）")
                .accessibilityLabel("MIDI 音色設定")
                Button { library.chooseFiles(banks: false) } label: {
                    Label("MIDI を開く…", systemImage: "music.note.list")
                }
                .help("MIDI ファイルを開く（⌘O）")
            }
        }
        .sheet(isPresented: $showSettings) {
            if let bank = library.bank {
                MIDISettings(bank: bank, settings: library.configuration, audition: library.audition) { config in
                    try library.apply(config, to: bank)
                }
            }
        }
        .sheet(isPresented: $showImports) {
            if let bank = library.bank, let original = library.original {
                PresetImports(library: library, bank: bank, original: original)
            }
        }
        .onChange(of: library.selected) {
            showSettings = false
            showImports = false
        }
        .dropDestination(for: URL.self) { urls, _ in
            library.open(urls)
            return !urls.isEmpty
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 3).padding(4)
                    .allowsHitTesting(false)
            }
        }
        .alert("ファイルまたは再生を確認してください", isPresented: Binding(
            get: { library.error != nil }, set: { if !$0 { library.error = nil } }
        )) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }
}

private struct Presets: View {
    struct Row: Identifiable {
        let id: Int
        let preset: SoundFont.Preset
    }
    let bank: SoundFont
    let imports: Library.Imports
    let audition: (SoundFont.Preset) -> Void
    let stop: () -> Void
    @State private var filter = ""
    @State private var selected: Int?
    @State private var performance: Row?

    private func playLive(_ index: Int) {
        stop()
        performance = Row(id: index, preset: bank.presets[index])
    }
    private var rows: [Row] {
        bank.presets.enumerated().compactMap { i, p in
            guard filter.isEmpty || p.name.localizedCaseInsensitiveContains(filter) ||
                    String(p.program) == filter || String(p.bank) == filter else { return nil }
            return Row(id: i, preset: p)
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(bank.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text("\(bank.bitDepth) bit  ·  \(bank.presets.count) 音色").foregroundStyle(.secondary)
            }
            Spacer()
            TextField("音色を検索", text: $filter).frame(maxWidth: 170)
            Button {
                if let selected { audition(bank.presets[selected]) }
            } label: { Label("試聴", systemImage: "speaker.wave.2") }
            .disabled(selected == nil)
            Button {
                if let selected { playLive(selected) }
            } label: { Label("演奏", systemImage: "pianokeys") }
            .help("画面鍵盤、キーボード、MIDI 入力で演奏")
            .disabled(selected == nil)
        }
        .padding(18)
        Table(rows, selection: $selected) {
            TableColumn("Bank") { row in
                Text(String(row.preset.bank)).monospacedDigit().foregroundStyle(.secondary)
            }.width(54)
            TableColumn("Program") { row in
                Text(String(row.preset.program)).monospacedDigit().foregroundStyle(.secondary)
            }.width(72)
            TableColumn("音色") { row in
                HStack {
                    Image(systemName: row.preset.bank == 128 ? "square.grid.3x3.fill" : "music.note")
                        .font(.caption).foregroundStyle(.secondary).frame(width: 18)
                    Text(row.preset.name)
                    if imports[.init(bank: row.preset.bank, program: row.preset.program)] != nil {
                        Image(systemName: "square.stack.3d.up").font(.caption)
                            .foregroundStyle(.secondary).help("別の音源から追加した音色")
                            .accessibilityLabel("追加音色")
                    }
                }
            }
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            if let id = ids.first {
                Button("試聴") { audition(bank.presets[id]) }
                Button("ライブ演奏…") { playLive(id) }
            }
        } primaryAction: { ids in
            if let id = ids.first { audition(bank.presets[id]) }
        }
        .onChange(of: filter) { selected = nil }
        .sheet(item: $performance) { row in LiveKeyboardView(font: bank, preset: row.preset) }
    }
}

private struct Transport: View {
    @ObservedObject var library: Library
    @ObservedObject var player: MIDIPlayer

    private func clock(_ time: TimeInterval) -> String {
        let seconds = Int(min(3_600_000, max(0, time)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        let active = player.state == .playing || player.state == .paused
        let duration = player.duration > 0 ? player.duration : (library.song.map { $0.duration + library.songTail } ?? 0)
        HStack(spacing: 16) {
            Button(action: library.toggle) {
                Image(systemName: player.state == .playing && !library.previewing ? "pause.fill" : "play.fill")
                    .frame(width: 18, height: 22)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.space, modifiers: [])
            .disabled(library.song == nil || library.bank == nil || library.loadingSong)
            .help("再生 / 一時停止")
            Button(action: library.stop) { Image(systemName: "stop.fill") }
                .buttonStyle(.borderless).disabled(!active).help("停止")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if library.previewing { Text("音色の試聴") }
                    else if library.loadingSong { Text("読み込み中…") }
                    else if player.isWaitingForOutput {
                        Text("出力先が変わりました。再生ボタンで続きから聴けます。")
                    }
                    else if library.song != nil { Text(library.songName).lineLimit(1).truncationMode(.middle) }
                    else {
                        Button("MIDI ファイルを開く…") { library.chooseFiles(banks: false) }
                            .buttonStyle(.link)
                    }
                    Spacer()
                    Text("\(clock(player.currentTime)) / \(clock(duration))")
                        .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value: duration > 0 ? min(player.currentTime / duration, 1) : 0)
                    .controlSize(.small)
            }
            HStack(spacing: 6) {
                Image(systemName: library.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                    .foregroundStyle(.secondary)
                Slider(value: $library.volume).frame(width: 90).accessibilityLabel("音量")
            }
        }
        .padding(18)
    }
}
