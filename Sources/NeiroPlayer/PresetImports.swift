// SPDX-License-Identifier: MIT
import NeiroKit
import SwiftUI

struct PresetImports: View {
    private struct Row: Identifiable {
        let id: SoundFontImport
        let name: String
        var source: SoundFontAddress { id.source }
        var destination: SoundFontAddress { id.destination }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: Library
    let bank: SoundFont
    private let originals: Set<SoundFontAddress>
    private let sources: [SoundFontReference]
    @State private var draft: Library.Assignments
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
        _draft = State(initialValue: library.assignments)
        _sourceID = State(initialValue: options.first { active.contains($0.id) }?.id ?? options.first?.id)
    }

    private var lost: Set<UUID> {
        Set(draft.values.map(\.id)).subtracting(sources.map(\.id))
    }

    private func selected(_ row: Row) -> Bool {
        guard let owner = draft[row.destination] else { return false }
        return owner.id == sourceID && row.source == owner.address
    }

    private var matches: [Row] {
        var aliases = [SoundFontAddress: [SoundFontAddress]]()
        for (target, owner) in draft where owner.id == sourceID && owner.address != target {
            aliases[owner.address, default: []].append(target)
        }
        var visible: [Row] = []
        for row in rows {
            let destinations = aliases[row.source, default: []].sorted { ($0.bank, $0.program) < ($1.bank, $1.program) }
            for destination in [row.source] + destinations {
                let item = Row(id: .init(source: row.source, destination: destination), name: row.name)
                if onlyChecked && !selected(item) { continue }
                if query.isEmpty || item.name.localizedCaseInsensitiveContains(query) ||
                    [item.source, destination].contains(where: {
                        String($0.bank) == query || String($0.program) == query || "\($0.bank):\($0.program)" == query
                    }) {
                    visible.append(item)
                }
            }
        }
        return visible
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
                return seen.insert(pair).inserted ? Row(id: .init(source: pair, destination: pair), name: preset.name) : nil
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func check(_ row: Row) -> Binding<Bool> {
        Binding(get: { selected(row) }, set: { include in
            if include, let sourceID {
                draft[row.destination] = .init(id: sourceID, address: row.source)
            } else if selected(row) {
                draft.removeValue(forKey: row.destination)
            }
        })
    }

    @ViewBuilder private func target(_ row: Row) -> some View {
        let label = "\(row.destination.bank):\(row.destination.program)"
        if let owner = draft[row.destination], !selected(row) {
            let name = sources.first { $0.id == owner.id }?.filename ?? "追加元なし"
            Text("\(name) \(owner.address.bank):\(owner.address.program)")
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        } else if originals.contains(row.destination) {
            Text("\(label) を置き換え").foregroundStyle(.orange)
        } else {
            Text("\(label) に追加").foregroundStyle(.secondary)
        }
    }

    private var list: some View {
        Table(matches) {
            TableColumn("使用") { row in
                Toggle("使用 \(row.name) → \(row.destination.bank):\(row.destination.program)", isOn: check(row))
                    .labelsHidden().toggleStyle(.checkbox)
            }.width(40)
            TableColumn("Bank") { row in Text(String(row.source.bank)).monospacedDigit() }.width(54)
            TableColumn("PC") { row in Text(String(row.source.program)).monospacedDigit() }.width(40)
            TableColumn("音色") { row in Text(row.name).lineLimit(1) }
            TableColumn("適用先") { row in target(row) }.width(min: 146, ideal: 180)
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
                try await library.applyAssignments(requested, to: bank)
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
                        AddressList(available: Set(rows.map(\.source))) { requested in
                            guard let sourceID else { return }
                            var next = draft
                            for item in requested {
                                next[item.destination] = .init(id: sourceID, address: item.source)
                            }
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
                    Text("一覧から外れた音源の音色が \(draft.values.filter { lost.contains($0.id) }.count) 件あります。")
                    Spacer()
                    Button("現在の追加元に変更") {
                        if let sourceID {
                            let missing = lost
                            draft = draft.mapValues { source in
                                missing.contains(source.id) ? .init(id: sourceID, address: source.address) : source
                            }
                        }
                    }
                    .disabled(sourceID == nil || loading || rows.isEmpty)
                    Button("該当分を解除") {
                        let missing = lost
                        draft = draft.filter { !missing.contains($0.value.id) }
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
                    draft = draft.filter { $0.value.id != sourceID }
                }
                .disabled(sourceID == nil || !draft.values.contains { $0.id == sourceID })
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
                Button(library.importsPending && draft == library.assignments ? "再試行" : "適用") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!lost.isEmpty || (draft == library.assignments && !library.importsPending))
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
    let choose: ([SoundFontImport]) -> Void
    @State private var text = ""
    @State private var warning: String?

    private func select() {
        let list: [SoundFontImport]
        do {
            list = try SoundFontImport.parseList(text)
        } catch {
            warning = "追加元と適用先を確認してください。同じ適用先には 1 音色だけ指定できます。"
            return
        }
        let missing = list.map(\.source).filter { !available.contains($0) }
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
            Text("0 から数えた Bank:PC をカンマで区切ります。別の番号で使うときは「追加元=適用先」と書きます。0:0=8:107 と入力すると、0:0 を残して 8:107 に追加できます。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("例　0:0=8:107, 0:4, 128:0", text: $text, axis: .vertical)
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
