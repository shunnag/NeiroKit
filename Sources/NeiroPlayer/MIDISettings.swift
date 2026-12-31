// SPDX-License-Identifier: MIT
import AppKit
import NeiroKit
import SwiftUI
import UniformTypeIdentifiers

extension MIDIProfile {
    var title: String {
        switch self {
        case .automatic: "自動"
        case .gm: "GM"
        case .gm2: "GM2（音色選択）"
        case .sc55: "SC-55（初代）"
        case .sc55Map: "GS・SC-55 マップ"
        case .sc88: "GS・SC-88"
        case .sc88Pro: "GS・SC-88Pro"
        case .xg: "XG"
        case .xgLite: "XGlite（339音色）"
        case .xgLiteExtended: "XGlite（458音色）"
        case .mt32: "MT-32・CM-32L"
        @unknown default: rawValue
        }
    }
}

private extension MIDIToneKind {
    var title: String {
        switch self {
        case .melodic: "通常音色"
        case .drum: "ドラム"
        case .sfx: "効果音"
        case .sfxKit: "効果音キット"
        case .vl: "VL-XG"
        case .sg: "SG 歌声メロディー"
        @unknown default: rawValue
        }
    }
}

private struct RuleRow: Identifiable {
    let id: Int
    let rule: MIDIMapping
}

struct MIDISettings: View {
    @Environment(\.dismiss) private var dismiss
    let bank: SoundFont
    private let coverage: GeneralMIDICoverage
    let audition: (SoundFont.Preset) -> Void
    let apply: (MIDIConfiguration) throws -> Void
    @State private var config: MIDIConfiguration
    @State private var selection: Int?
    @State private var editor: RuleRow?
    @State private var error: String?

    init(bank: SoundFont, settings: MIDIConfiguration, audition: @escaping (SoundFont.Preset) -> Void,
         apply: @escaping (MIDIConfiguration) throws -> Void) {
        self.bank = bank
        coverage = bank.generalMIDICoverage
        self.audition = audition
        self.apply = apply
        _config = State(initialValue: settings)
    }

    private var rows: [RuleRow] {
        config.mappings.enumerated().map { RuleRow(id: $0.offset, rule: $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3").font(.title).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MIDI 音色設定").font(.title2.bold())
                    Text(bank.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Picker("初期モード", selection: $config.profile) {
                    ForEach(MIDIProfile.allCases, id: \.self) { Text($0.title).tag($0) }
                }.frame(width: 240)
                Spacer()
                Stepper(value: $config.deviceNumber, in: 0...15) {
                    Text(String(format: "機器 ID  %02Xh", Int(config.deviceNumber) + 16)).monospacedDigit()
                }.fixedSize()
            }
            Text(config.profile == .mt32
                 ? "CM-64 は LA 側に対応します。初期受信は 2〜9 とリズムの 10 です。曲から転送される音色データは無視します。"
                 : "曲中の初期化メッセージでモードが切り替わります。自動の場合、GS Reset は SC-88Pro を選びます。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("この音源の割り当て").font(.headline)
                    Spacer()
                    Text("GM 基本音 \(coverage.programCount)/128　打楽器 \(coverage.percussionKeyCount)/47")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .help("手動設定や代替音を使う前の SF2 の収録範囲です。音色や音量は試聴で確認してください。")
                }
                Table(rows, selection: $selection) {
                    TableColumn("マップ") { row in Text(row.rule.map.title) }.width(126)
                    TableColumn("種類") { row in Text(row.rule.kind.title) }.width(124)
                    TableColumn("Bank / PC") { row in
                        Text("\(row.rule.variation) / \(row.rule.program)").monospacedDigit()
                    }.width(82)
                    TableColumn("再生する音色") { row in Text(targetName(row.rule)).lineLimit(1) }
                }
                .overlay {
                    if config.mappings.isEmpty {
                        Text("現在は内蔵の音色選択を使用します。").foregroundStyle(.secondary)
                    }
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let id = ids.first { Button("編集…") { edit(id) } }
                } primaryAction: { ids in
                    if let id = ids.first { edit(id) }
                }
                HStack {
                    Button("追加…", systemImage: "plus") {
                        let initial: MIDIProfile = config.profile == .automatic ? .sc88Pro : config.profile
                        editor = RuleRow(id: config.mappings.count, rule: MIDIMapping(
                            map: initial, program: 0, target: bank.presets.first.map {
                                SoundFontAddress(bank: $0.bank, program: $0.program)
                            }))
                    }
                    Button("編集…") { if let selection { edit(selection) } }.disabled(selection == nil)
                    Button("削除") {
                        if let selection, config.mappings.indices.contains(selection) {
                            config.mappings.remove(at: selection)
                            self.selection = nil
                        }
                    }.disabled(selection == nil)
                    Spacer()
                    Text("\(config.mappings.count) 件").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 20) {
                Toggle("未収録の VL 音色を GM で代用", isOn: $config.useGMForMissingVL)
                    .toggleStyle(.checkbox)
                    .help("XG と XGlite の VL 音色がないときに、近い GM 音色を試します。手動設定と消音を優先します。")
                Toggle("VL の息の強さを反映", isOn: $config.useBreathForVLPressure)
                    .toggleStyle(.checkbox)
                    .help("XG の VL 音色でブレス（通常 CC2）を圧力に割り当てます。曲の中で設定を変えるとそちらを使います。")
                Toggle("旋律音色の音域を拡張", isOn: $config.extendMelodicRange)
                    .toggleStyle(.checkbox)
                    .help("音域の外では端のサンプルを移調します。音域内の空白と打楽器には適用しません。")
            }
            Divider()
            HStack {
                Button("JSON を読み込む…") { load() }
                Button("書き出す…") { save() }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("適用") {
                    do { try apply(config); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 696, height: 490)
        .sheet(item: $editor) { row in
            RuleEditor(bank: bank, rule: row.rule, audition: audition) { rule in
                var next = config
                if row.id == next.mappings.count { next.mappings.append(rule) }
                else { next.mappings[row.id] = rule }
                try next.validate(for: bank)
                config = next
                selection = row.id
            }
        }
        .alert("音色設定を確認してください", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func targetName(_ rule: MIDIMapping) -> String {
        guard let t = rule.target else { return "無音" }
        let name = bank.presets.first { $0.bank == t.bank && $0.program == t.program }?.name ?? ""
        return "\(t.bank):\(t.program)  \(name)"
    }

    private func edit(_ id: Int) {
        guard config.mappings.indices.contains(id) else { return }
        editor = RuleRow(id: id, rule: config.mappings[id])
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let next = try MIDIConfiguration(contentsOf: url)
            try next.validate(for: bank)
            selection = nil
            config = next
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "NeiroKit.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: url, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }
}

private struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let bank: SoundFont
    let audition: (SoundFont.Preset) -> Void
    let save: (MIDIMapping) throws -> Void
    @State private var map: MIDIProfile
    @State private var kind: MIDIToneKind
    @State private var variation: String
    @State private var program: String
    @State private var mute: Bool
    @State private var selected: Int?
    @State private var query = ""
    @State private var error: String?

    init(bank: SoundFont, rule: MIDIMapping, audition: @escaping (SoundFont.Preset) -> Void,
         save: @escaping (MIDIMapping) throws -> Void) {
        self.bank = bank
        self.audition = audition
        self.save = save
        _map = State(initialValue: rule.map)
        _kind = State(initialValue: rule.kind)
        _variation = State(initialValue: String(rule.variation))
        _program = State(initialValue: String(rule.program))
        _mute = State(initialValue: rule.target == nil)
        _selected = State(initialValue: bank.presets.firstIndex {
            $0.bank == rule.target?.bank && $0.program == rule.target?.program
        })
    }

    private var choices: [Int] {
        bank.presets.indices.filter { i in
            let p = bank.presets[i]
            return query.isEmpty || p.name.localizedCaseInsensitiveContains(query) ||
                String(p.bank) == query || String(p.program) == query
        }
    }

    private var hasBank: Bool {
        map != .gm && map != .mt32 && kind != .drum && kind != .sfxKit && kind != .sg
    }

    private func supports(_ type: MIDIToneKind, on profile: MIDIProfile) -> Bool {
        if type == .sg { return profile == .xg }
        return profile.isXG || type == .melodic || type == .drum
    }
    private var fixedKit: Bool { map == .mt32 && kind == .drum }
    private var result: MIDIMapping? {
        guard let pc = UInt8(fixedKit ? "0" : program), pc < 128, let b = UInt8(hasBank ? variation : "0"), b < 128,
              kind != .vl || b <= 3 || (112...119).contains(b),
              supports(kind, on: map), mute || selected != nil else { return nil }
        let patch = selected.map { bank.presets[$0] }
        return MIDIMapping(map: map, kind: kind, variation: b, program: pc,
                           target: mute ? nil : patch.map { .init(bank: $0.bank, program: $0.program) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("音色の割り当て").font(.title2.bold())
            HStack {
                Picker("マップ", selection: $map) {
                    ForEach(MIDIProfile.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: map) { _, value in
                    if !supports(kind, on: value) { kind = .melodic }
                }
                Picker("種類", selection: $kind) {
                    ForEach(MIDIToneKind.allCases, id: \.self) { type in
                        if supports(type, on: map) { Text(type.title).tag(type) }
                    }
                }
            }
            HStack {
                Text(map.isXG || map == .gm2 ? "CC32" : "CC0")
                TextField("0", text: hasBank ? $variation : .constant("0")).frame(width: 44).disabled(!hasBank)
                Text("PC")
                TextField("0", text: fixedKit ? .constant("0") : $program).frame(width: 44).disabled(fixedKit)
                Group {
                    if kind == .sg { Text("CC0 は 82。単音で演奏し、歌詞は発音しません") }
                    else if kind == .vl { Text("CC32 は 0〜3 または 112〜119") }
                    else { Text("0〜127、10 進数") }
                }.foregroundStyle(.secondary)
                Spacer()
                Toggle("無音にする", isOn: $mute)
            }
            Divider()
            HStack {
                Text("再生する音色").font(.headline)
                Button("試聴", systemImage: "speaker.wave.2") {
                    if let selected { audition(bank.presets[selected]) }
                }
                .disabled(selected == nil)
                .help("選択中の音色を試聴します。再生中の曲は停止します。")
                Spacer()
                TextField("音色名・バンク・PC", text: $query).frame(width: 190)
            }.disabled(mute)
            PresetChoices(bank: bank, choices: choices, selected: $selected)
                .disabled(mute).opacity(mute ? 0.55 : 1)
            HStack {
                if let error { Text(error).foregroundStyle(.red).lineLimit(2) }
                else if !mute, let selected {
                    let p = bank.presets[selected]
                    Text("\(p.bank):\(p.program)  \(p.name)").lineLimit(1)
                }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("決定") {
                    guard let result else { return }
                    do { try save(result); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .disabled(result == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 550, height: 450)
    }
}

/// The selected bank can have thousands of presets. Only construct visible rows.
private struct PresetChoices: View {
    let bank: SoundFont
    let choices: [Int]
    @Binding var selected: Int?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(choices, id: \.self) { i in
                        let p = bank.presets[i]
                        Button {
                            focused = true
                            selected = i
                        } label: {
                            HStack {
                                Text("\(p.bank):\(p.program)").monospacedDigit()
                                    .frame(width: 66, alignment: .leading)
                                Text(p.name).lineLimit(1)
                                Spacer()
                                if selected == i { Image(systemName: "checkmark") }
                            }
                            .padding(.horizontal, 10).frame(height: 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(selected == i ? Color.accentColor.opacity(0.18) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityAddTraits(selected == i ? .isSelected : [])
                    }
                }.padding(5)
            }
            .focusable().focused($focused)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if choices.isEmpty { Text("一致する音色はありません。").foregroundStyle(.secondary) }
            }
            .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            .onChange(of: choices) { _, rows in
                if let id = rows.first { proxy.scrollTo(id, anchor: .top) }
            }
            .onMoveCommand { direction in
                guard !choices.isEmpty, direction == .up || direction == .down else { return }
                let current = selected.flatMap { choices.firstIndex(of: $0) }
                let offset = direction == .up ? -1 : 1
                let next = min(choices.count - 1, max(0, (current ?? -offset) + offset))
                selected = choices[next]
                proxy.scrollTo(choices[next])
            }
        }
    }
}
