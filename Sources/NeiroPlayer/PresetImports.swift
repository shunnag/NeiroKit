// SPDX-License-Identifier: MIT
import NeiroKit
import SwiftUI

struct PresetImports: View {
    private struct Row: Identifiable {
        let id: SoundFontAddress
        let name: String
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: Library
    let bank: SoundFont
    private let originals: Set<SoundFontAddress>
    private let sources: [SoundFontReference]
    @State private var draft: Library.Imports
    @State private var sourceID: UUID?
    @State private var rows: [Row] = []
    @State private var query = ""
    @State private var onlyChecked = false
    @State private var showAddresses = false
    @State private var loading = false
    @State private var saving = false
    @State private var failure: String?
    @State private var saveTask: Task<Void, Never>?

    init(library: Library, bank: SoundFont, original: SoundFont) {
        self.library = library
        self.bank = bank
        originals = Set(original.presets.map { .init(bank: $0.bank, program: $0.program) })
        let options = library.references.filter { $0.id != library.selected }
        sources = options
        let active = Set(library.imports.values)
        _draft = State(initialValue: library.imports)
        _sourceID = State(initialValue: options.first { active.contains($0.id) }?.id ?? options.first?.id)
    }

    private var lost: Set<UUID> {
        Set(draft.values).subtracting(sources.map(\.id))
    }

    private var matches: [Row] {
        rows.filter { row in
            if onlyChecked && draft[row.id] != sourceID { return false }
            return query.isEmpty || row.name.localizedCaseInsensitiveContains(query) ||
                String(row.id.bank) == query || String(row.id.program) == query ||
                "\(row.id.bank):\(row.id.program)" == query
        }
    }

    private func load() async {
        rows = []
        query = ""
        onlyChecked = false
        failure = nil
        guard let ref = sources.first(where: { $0.id == sourceID }) else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let list = try await Task.detached(priority: .userInitiated) {
                var entry = ref
                return try entry.open().presets
            }.value
            guard !Task.isCancelled, sourceID == ref.id else { return }
            var seen = Set<SoundFontAddress>()
            rows = list.compactMap { preset in
                let pair = SoundFontAddress(bank: preset.bank, program: preset.program)
                return seen.insert(pair).inserted ? Row(id: pair, name: preset.name) : nil
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func check(_ pair: SoundFontAddress) -> Binding<Bool> {
        Binding(get: { draft[pair] == sourceID }, set: { include in
            if include { draft[pair] = sourceID }
            else if draft[pair] == sourceID { draft.removeValue(forKey: pair) }
        })
    }

    private var list: some View {
        Table(matches) {
            TableColumn("使用") { row in
                Toggle("使用 \(row.name)", isOn: check(row.id)).labelsHidden().toggleStyle(.checkbox)
            }.width(40)
            TableColumn("Bank") { row in Text(String(row.id.bank)).monospacedDigit() }.width(54)
            TableColumn("PC") { row in Text(String(row.id.program)).monospacedDigit() }.width(40)
            TableColumn("音色") { row in Text(row.name).lineLimit(1) }
            TableColumn("適用先") { row in
                if let id = draft[row.id], id != sourceID {
                    Text(sources.first { $0.id == id }?.filename ?? "追加元なし")
                        .truncationMode(.middle).foregroundStyle(.secondary)
                } else if originals.contains(row.id) {
                    Text("元の音色を置き換え").foregroundStyle(.orange)
                } else {
                    Text("追加").foregroundStyle(.secondary)
                }
            }.width(min: 126, ideal: 140)
        }
        .overlay {
            if loading { ProgressView() }
            else if rows.isEmpty && sources.isEmpty {
                ContentUnavailableView("別の音源が必要です", systemImage: "pianokeys",
                    description: Text("サイドバーの＋で別の SF2 を追加してから、使用する音源を選び直してください。"))
            } else if !rows.isEmpty && matches.isEmpty {
                ContentUnavailableView("該当する音色がありません", systemImage: "magnifyingglass")
            }
        }
    }

    private func save() {
        failure = nil
        saving = true
        let requested = draft
        saveTask = Task {
            defer { saving = false }
            do {
                try await library.applyImports(requested, to: bank)
                dismiss()
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("音色の組み合わせ").font(.title2.bold())
            Text("「\(bank.name)」で使う音色を選びます。Bank と PC が同じ場合は選んだ音色を優先します。")
                .lineLimit(2).truncationMode(.middle)
            HStack {
                Picker("追加元", selection: $sourceID) {
                    if sources.isEmpty { Text("音源なし").tag(nil as UUID?) }
                    ForEach(sources) { entry in
                        Text(entry.filename).tag(Optional(entry.id))
                    }
                }
                .disabled(sources.isEmpty)
                Button("番号で選択…") { showAddresses = true }
                    .disabled(loading || rows.isEmpty)
                    .popover(isPresented: $showAddresses) {
                        AddressList(available: Set(rows.map(\.id))) { requested in
                            guard let sourceID else { return }
                            var next = draft
                            for address in requested { next[address] = sourceID }
                            draft = next
                            onlyChecked = true
                            query = ""
                        }
                    }
                Toggle("選択分のみ", isOn: $onlyChecked)
                TextField("音色名・Bank:PC", text: $query).frame(width: 164)
            }
            if !lost.isEmpty {
                HStack {
                    Text("一覧から外れた音源の音色が \(draft.values.filter(lost.contains).count) 件あります。")
                    Spacer()
                    Button("現在の追加元に変更") {
                        if let sourceID {
                            let missing = lost
                            draft = draft.mapValues { missing.contains($0) ? sourceID : $0 }
                        }
                    }
                    .disabled(sourceID == nil || loading || rows.isEmpty)
                    Button("該当分を解除") {
                        let missing = lost
                        draft = draft.filter { !missing.contains($0.value) }
                    }
                }
                .font(.callout)
            }
            list
            HStack {
                Text("全体で \(draft.count) 音色、うち \(draft.keys.filter(originals.contains).count) 音色を置き換え")
                    .monospacedDigit()
                Spacer()
                Button("選択中の追加元を解除") {
                    draft = draft.filter { $0.value != sourceID }
                }
                .disabled(sourceID == nil || !draft.values.contains { $0 == sourceID })
                Button("すべて解除") { draft.removeAll() }.disabled(draft.isEmpty)
            }
            Text("SF2 は変更しません。組み合わせは音源ごとに保存します。適用すると再生が止まります。")
                .font(.callout).foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(library.importsPending && draft == library.imports ? "再試行" : "適用") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!lost.isEmpty || (draft == library.imports && !library.importsPending))
            }
        }
        .padding(20)
        .frame(minWidth: 650, idealWidth: 696, minHeight: 480, idealHeight: 556)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task(id: sourceID) { await load() }
        .onDisappear { saveTask?.cancel() }
    }
}

private struct AddressList: View {
    @Environment(\.dismiss) private var dismiss
    let available: Set<SoundFontAddress>
    let choose: ([SoundFontAddress]) -> Void
    @State private var text = ""
    @State private var warning: String?

    private func select() {
        guard let list = try? SoundFontAddress.parseList(text) else {
            warning = "「0:0,0:4」のように Bank と PC の組をカンマで区切ってください。"
            return
        }
        let missing = list.filter { !available.contains($0) }
        if !missing.isEmpty {
            let names = missing.prefix(5).map { "\($0.bank):\($0.program)" }.joined(separator: ", ")
            warning = "この音源にない音色が \(missing.count) 件あります（\(names)）。選択は変更していません。"
            return
        }
        choose(list)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("番号でまとめて選択").font(.headline)
            Text("0 から数えた Bank:PC をカンマで区切ります。指定した番号は現在の追加元に切り替わります。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("例　0:0, 0:4, 128:0", text: $text, axis: .vertical)
                .lineLimit(2...5).monospacedDigit()
                .onChange(of: text) { warning = nil }
            if let warning {
                Text(warning).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }
                Button("選択") { select() }.buttonStyle(.borderedProminent).disabled(text.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
