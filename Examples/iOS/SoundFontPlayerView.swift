// SPDX-License-Identifier: MIT
// Add this view to an iOS 18+ SwiftUI app that links NeiroKit.
import Foundation
import NeiroKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SoundFontPlayerView: View {
    @StateObject private var player = MIDIPlayer()
    @AppStorage("example.selectedSoundFont") private var saved = Data()
    @AppStorage("example.initialProfile") private var profile = MIDIProfile.automatic
    @State private var font: SoundFont?
    @State private var song: MIDIFile?
    @State private var title = ""
    @State private var choosingBank = true
    @State private var showPicker = false
    @State private var loading = false
    @State private var message: String?
    @State private var playback: Task<Void, Never>?
    #if NEIRO_LIVE_EXAMPLE
    @State private var live = false
    #endif
    private struct Selection {
        let id = UUID()
        let url: URL
        let bank: Bool
    }
    @State private var selection: Selection?

    var body: some View {
        NavigationStack {
            Form {
                Section("SoundFont") {
                    if let font {
                        LabeledContent(font.name, value: "\(font.presets.count) presets")
                    }
                    Button("Choose a SoundFont…") { choose(bank: true) }
                        .disabled(loading)
                    #if NEIRO_LIVE_EXAMPLE
                    Button {
                        stop()
                        live = true
                    } label: { Label("ライブ演奏", systemImage: "pianokeys") }
                    .disabled(font == nil || loading)
                    #endif
                }
                Section("Song") {
                    if !title.isEmpty { Text(title) }
                    Button("Choose a MIDI file…") { choose(bank: false) }
                        .disabled(loading)
                    Picker("Initial mode", selection: $profile) {
                        Text("Automatic").tag(MIDIProfile.automatic)
                        Text("General MIDI").tag(MIDIProfile.gm)
                        Text("GM2 · Tone selection").tag(MIDIProfile.gm2)
                        Text("GS · SC-55").tag(MIDIProfile.sc55)
                        Text("GS · SC-55 map").tag(MIDIProfile.sc55Map)
                        Text("GS · SC-88").tag(MIDIProfile.sc88)
                        Text("GS · SC-88Pro").tag(MIDIProfile.sc88Pro)
                        Text("XG").tag(MIDIProfile.xg)
                        Text("XGlite · 339").tag(MIDIProfile.xgLite)
                        Text("XGlite · 458").tag(MIDIProfile.xgLiteExtended)
                        Text("MT-32 / CM-32L").tag(MIDIProfile.mt32)
                    }
                    .disabled(player.state == .playing || player.state == .paused)
                }
                Section {
                    if loading { ProgressView("Opening file…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                    if player.isWaitingForOutput {
                        Text("Audio output changed. Tap Resume to continue.")
                    }
                    if player.duration > 0 {
                        ProgressView(value: player.currentTime, total: player.duration)
                    }
                    HStack {
                        if player.state == .playing {
                            Button("Pause") { player.pause() }
                        } else if player.state == .paused {
                            Button("Resume") { player.resume() }
                        } else {
                            Button("Play") { play() }
                                .disabled(font == nil || song == nil || loading)
                        }
                        Spacer()
                        Button("Stop") { stop() }
                            .disabled(player.state != .playing && player.state != .paused)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .navigationTitle("MIDI Player")
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: choosingBank
            ? [UTType(filenameExtension: "sf2") ?? .data]
            : ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }) { result in
            do { selection = Selection(url: try result.get(), bank: choosingBank) }
            catch { message = error.localizedDescription }
        }
        .task(id: selection?.id) {
            if let selection {
                await load(selection.url, bank: selection.bank)
            } else if !saved.isEmpty && font == nil {
                await load(nil, bank: true)
            }
        }
        .onDisappear { stop() }
        #if NEIRO_LIVE_EXAMPLE
        .sheet(isPresented: $live) {
            if let font, let preset = font.presets.first {
                LiveKeyboardView(font: font, preset: preset)
            }
        }
        #endif
    }

    private func choose(bank: Bool) {
        choosingBank = bank
        showPicker = true
    }

    private func load(_ url: URL?, bank: Bool) async {
        stop()
        loading = true
        message = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            if bank {
                let previous = saved
                let (opened, bookmark) = try await Task.detached(priority: .userInitiated) {
                    var entry: SoundFontReference
                    if let url { entry = try SoundFontReference(url: url) }
                    else { entry = try JSONDecoder().decode(SoundFontReference.self, from: previous) }
                    let bank = try entry.open()
                    return (bank, try JSONEncoder().encode(entry))
                }.value
                guard !Task.isCancelled else { return }
                font = opened
                saved = bookmark
            } else if let url {
                let file = try await Task.detached(priority: .userInitiated) { try MIDIFile(contentsOf: url) }.value
                guard !Task.isCancelled else { return }
                title = url.lastPathComponent
                song = file
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = error.localizedDescription
        }
    }

    private func play() {
        guard let font, let song else { return }
        stop()
        message = nil
        player.pausesOnOutputChange = true
        playback = Task {
            do {
                try await player.play(song, soundFont: font, polyphony: 64,
                                      configuration: .init(profile: profile))
            }
            catch is CancellationError { }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    private func stop() {
        playback?.cancel()
        playback = nil
        player.stop()
    }
}
