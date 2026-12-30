import SwiftUI
import UniformTypeIdentifiers

struct DictionaryView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var editing: DictionaryEntry?
    @State private var importing = false
    @State private var choosingFolder = false
    @State private var importResult: String?

    var body: some View {
        List {
            Section { DictionarySyncView { choosingFolder = true; importing = true } }
            Section {
                if settings.dictionary.isEmpty {
                    ContentUnavailableView("辞書は空です", systemImage: "character.book.closed",
                                           description: Text("固有名詞や専門用語を登録すると、聞き取りやすくなります。Mac 版の JSON も読み込めます。"))
                }
                ForEach(settings.dictionary) { e in
                    Button { editing = e } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.written).foregroundStyle(Color.primary)
                            if !e.readings.isEmpty { Text(e.readings).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                .onDelete { settings.dictionary.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("辞書")
        .toolbar {
            ToolbarItem { Button("読み込む", systemImage: "square.and.arrow.down") { choosingFolder = false; importing = true } }
            ToolbarItem { Button("追加", systemImage: "plus") { editing = DictionaryEntry(written: "", readings: "") } }
        }
        .sheet(item: $editing) { e in EntryEditor(entry: e, save: save) }
        .fileImporter(isPresented: $importing, allowedContentTypes: choosingFolder ? [.folder] : [.json, .plainText]) { result in
            if choosingFolder {
                if case .success(let url) = result { DictionarySync.shared.connect(url) }
            } else { load(result) }
        }
        .alert(importResult ?? "", isPresented: .init(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {}
    }

    private func save(_ e: DictionaryEntry) {
        if let i = settings.dictionary.firstIndex(where: { $0.id == e.id }) { settings.dictionary[i] = e }
        else { settings.dictionary = settings.dictionary.merging([e]) }
    }

    private func load(_ r: Swift.Result<URL, Error>) {
        guard case .success(let url) = r else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8), let list = DictionaryTransfer.parse(text) else {
            importResult = "辞書の JSON として読めませんでした"
            return
        }
        settings.dictionary = settings.dictionary.merging(list)
        importResult = "\(list.count) 語を読み込みました"
    }
}

private struct EntryEditor: View {
    @State var entry: DictionaryEntry
    let save: (DictionaryEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    private var written: String { entry.written.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("表記（例: GitHub）", text: $entry.written).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("読み（例: ギットハブ）", text: $entry.readings).autocorrectionDisabled()
                Toggle("聞き取りやすくする", isOn: $entry.boost)
            }
            .navigationTitle("語").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { entry.written = written; save(entry); dismiss() }.disabled(written.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
