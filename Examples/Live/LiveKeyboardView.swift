// SPDX-License-Identifier: MIT
import CoreMIDI
import NeiroKit
import SwiftUI

extension View {
    @ViewBuilder
    func observeValue<Value: Equatable>(_ value: Value, _ action: @escaping (Value) -> Void) -> some View {
        if #available(macOS 14, iOS 17, *) {
            onChange(of: value) { _, new in action(new) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

/// Present as a sheet. The app supplies a user-selected SoundFont.
@MainActor
public struct LiveKeyboardView: View {
    private let font: SoundFont
    @State private var preset: SoundFont.Preset
    @StateObject private var session = Performance()
    @State private var frames: UInt32 = 0
    @State private var base = 60
    @State private var trim = true
    @State private var showPatches = false
    @State private var revision = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    #endif

    public init(font: SoundFont, preset: SoundFont.Preset) {
        self.font = font
        _preset = State(initialValue: preset)
    }

    private var compact: Bool {
        #if os(iOS)
        height == .compact
        #else
        false
        #endif
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            HStack {
                Image(systemName: "pianokeys").font(.title2).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("ライブ演奏").font(.headline)
                    if !compact {
                        Text(font.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Button { showPatches = true } label: {
                    HStack(spacing: 8) {
                        Text("\(preset.bank) / \(preset.program)").monospacedDigit().foregroundStyle(.secondary)
                        Text(preset.name).bold().lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("音色を選択、\(preset.name)")
                Spacer()
                if session.loading { ProgressView().controlSize(.small) }
                else if session.live == nil {
                    Button("演奏を再開", action: start).buttonStyle(.borderedProminent)
                }
            }
            if !compact {
                Divider()
                HStack {
                    Picker("MIDI 入力", selection: Binding(
                        get: { session.inputID }, set: { session.selectInput($0) }
                    )) {
                        Text("画面鍵盤のみ").tag(MIDIEndpointRef())
                        ForEach(session.inputs) { input in Text(input.name).tag(input.id) }
                    }
                    .pickerStyle(.menu)
                    Spacer(minLength: 0)
                    Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("MIDI 入力を更新")
                }
                HStack {
                    Text("バッファ")
                    Picker("バッファ", selection: $frames) {
                        Text("標準").tag(UInt32(0))
                        Text("128").tag(UInt32(128))
                        Text("64").tag(UInt32(64))
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .frame(maxWidth: 240)
                    Spacer(minLength: 0)
                }
                #if os(macOS)
                Text("フレーム数の変更は他のアプリの音声に影響する場合があります。停止時に同じ機器と設定を確認できれば、元に戻します。")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
                HStack(spacing: 10) {
                    Toggle("冒頭の標準無音を省く", isOn: $trim)
                        .fixedSize().font(.callout)
                    Spacer(minLength: 2)
                    Image(systemName: "speaker.wave.2").foregroundStyle(.secondary)
                    Slider(value: $session.volume, in: 0...1).frame(maxWidth: 140)
                        .accessibilityLabel("音量")
                }
            }
            if let message = session.message {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                HStack(spacing: 7) {
                    Button { base -= 12 } label: { Image(systemName: "minus").frame(width: 16, height: 16) }
                        .disabled(base <= ScreenSamples.bases.lowerBound).accessibilityLabel("1 オクターブ下げる")
                    Text("C\(base / 12 - 1)").font(.callout.monospacedDigit())
                    Button { base += 12 } label: { Image(systemName: "plus").frame(width: 16, height: 16) }
                        .disabled(base >= ScreenSamples.bases.upperBound).accessibilityLabel("1 オクターブ上げる")
                }
                Spacer()
                if let live = session.live {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        let n = live.lastRenderFrameCount
                        if live.overruns > 0 {
                            Text("入力超過 \(live.overruns)").foregroundStyle(.orange)
                        } else if n > 0 {
                            Text(String(format: "%.1f kHz · %d f · %.2f ms",
                                        live.sampleRate / 1000, n, Double(n) * 1000 / live.sampleRate))
                                .monospacedDigit().foregroundStyle(.secondary)
                                .accessibilityLabel("バッファの長さ \(n) フレーム")
                        }
                    }
                    .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer()
                Button("全消音", action: silence).disabled(session.live == nil)
            }
            ZStack {
                if let live = session.live {
                    Keys(live: live, samples: session.samples, base: $base).id(revision)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.1))
                        .overlay(Text(session.loading ? "音色を準備中…" : "停止中").foregroundStyle(.secondary))
                }
            }
            .frame(minHeight: compact ? 78 : 112, idealHeight: 146, maxHeight: 230)
            #if os(macOS)
            Text("鍵盤をクリックすると、A W S E D F T G Y H U J K でも演奏できます。")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .padding(compact ? 10 : 20)
        #if os(macOS)
        .frame(width: 640, height: 500)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            session.close()
        }
        #endif
        .onAppear { session.open(); start() }
        .onDisappear { session.close() }
        .observeValue(phase) { value in
            if value == .background { session.stop() }
            else if value == .inactive { silence() }
        }
        .observeValue(frames) { _ in start() }
        .observeValue(trim) { _ in start() }
        .observeValue(preset) { _ in start() }
        .observeValue(session.inputID) { _ in revision += 1 }
        .sheet(isPresented: $showPatches) { PatchList(font: font, selection: $preset) }
    }

    private func start() { session.start(font: font, preset: preset, frames: frames, trim: trim) }
    private func silence() {
        session.live?.panic()
        revision += 1
    }
}

private struct PatchList: View {
    let font: SoundFont
    @Binding var selection: SoundFont.Preset
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(font.presets.indices.filter { i in
                let p = font.presets[i]
                return query.isEmpty || p.name.localizedCaseInsensitiveContains(query) ||
                    String(p.program) == query || String(p.bank) == query
            }, id: \.self) { i in
                let p = font.presets[i]
                Button {
                    selection = p
                    dismiss()
                } label: {
                    HStack {
                        Text("\(p.bank) / \(p.program)").monospacedDigit().foregroundStyle(.secondary)
                        Text(p.name)
                        Spacer()
                        if p == selection { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "音色名、バンク、番号")
            .navigationTitle("音色を選択")
            .toolbar { Button("閉じる") { dismiss() } }
        }
        #if os(macOS)
        .frame(width: 440, height: 404)
        #endif
    }
}
