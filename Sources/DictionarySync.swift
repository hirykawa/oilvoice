import Combine
import CryptoKit
import Foundation
import SwiftUI

/// 辞書の JSON 入出力と同じく、表記単位で同期する。端末内の行 ID・ライブラリのパスは送らない。
struct DictionarySnapshot: Codable, Equatable {
    struct Word: Codable, Equatable {
        var written: String
        var readings: String
        var boost: Bool

        func combined(with other: Word) -> Word {
            let all = Set(readings.listItems() + other.readings.listItems())
            return Word(written: written, readings: all.sorted().joined(separator: ","), boost: boost || other.boost)
        }
    }

    struct Change: Codable, Equatable {
        var word: Word?   // nil は削除。古い端末から復活しないように残す
        var revision: Int64
        var writer: UUID
    }

    /// 削除の記録には表記や読みをそのまま残さない。
    private static func key(_ written: String) -> String {
        let normalized = written.precomposedStringWithCanonicalMapping
        return Data(SHA256.hash(data: Data(normalized.utf8))).base64EncodedString()
    }

    private var version = 1
    private var changes = [String: Change]()

    /// 既存の語は版 0 とし、初回に両方にあった読みを合わせる。以後は変更した語だけ版を進める。
    mutating func update(from entries: [DictionaryEntry], writer: UUID, initial: Bool) throws {
        var words = [String: Word]()
        for e in entries {
            guard !e.written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppError("表記が空の語を直すと同期を再開します")
            }
            let word = Word(written: e.written, readings: e.readings, boost: e.boost)
            let key = Self.key(e.written)
            words[key] = words[key]?.combined(with: word) ?? word
        }
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        for key in Set(changes.keys).union(words.keys) where changes[key]?.word != words[key] {
            let revision = initial ? 0 : max(now, (changes[key]?.revision ?? 0) + 1)
            changes[key] = Change(word: words[key], revision: revision, writer: writer)
        }
    }

    mutating func merge(_ other: Self) throws {
        guard other.version == 1 else { throw AppError("新しい形式の辞書です。OilVoice を更新してください") }
        for (key, change) in other.changes {
            guard (0...Int64.max / 2).contains(change.revision) else { throw AppError("同期用の辞書を読めません") }
            if let word = change.word {
                guard !word.written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      Self.key(word.written) == key else { throw AppError("同期用の辞書を読めません") }
            }
            guard let current = changes[key] else { changes[key] = change; continue }
            // 同時に書いた場合も、どちらの端末から見ても同じ結果になるようにする。
            var next = (current.revision, current.writer.uuidString) < (change.revision, change.writer.uuidString)
                ? change : current
            if next.revision == 0, let a = current.word, let b = change.word, a != b {
                next.word = a.combined(with: b)
            }
            changes[key] = next
        }
    }

    func entries(preserving local: [DictionaryEntry]) -> [DictionaryEntry] {
        var remaining = changes.compactMapValues(\.word)
        var result = [DictionaryEntry]()
        for e in local {
            guard let word = remaining.removeValue(forKey: Self.key(e.written)) else { continue }
            result.append(DictionaryEntry(id: e.id, written: e.written, readings: word.readings, boost: word.boost))
        }
        for word in remaining.values.sorted(by: { $0.written < $1.written }) {
            result.append(DictionaryEntry(written: word.written, readings: word.readings, boost: word.boost))
        }
        return result
    }
}

/// 端末ごとに別ファイルに書く。両方がオフラインで編集しても iCloud Drive 上で上書きし合わない。
struct DictionaryFolder: Codable, Equatable {
    let writer: UUID
    var bookmark: Data
    var name: String
    var snapshot: DictionarySnapshot?

    init(_ url: URL) throws {
        writer = UUID()
        name = url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    mutating func stage(_ entries: [DictionaryEntry]) throws {
        var merged = snapshot ?? DictionarySnapshot()
        try merged.update(from: entries, writer: writer, initial: snapshot == nil)
        snapshot = merged
    }

    mutating func exchange() throws {
        guard var merged = snapshot else { return }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if stale {
            bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        name = url.lastPathComponent
        let prefix = "OilVoice-Dictionary-"
        let filename = prefix + writer.uuidString + ".json"
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey])
        var previous: DictionarySnapshot?
        for file in files where file.lastPathComponent.hasPrefix(prefix) && file.pathExtension == "json" {
            let attrs = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey])
            guard attrs.isSymbolicLink != true else { throw AppError("同期用ファイルがリンクになっています") }
            if attrs.ubiquitousItemDownloadingStatus == .notDownloaded {
                try FileManager.default.startDownloadingUbiquitousItem(at: file)
                throw AppError("iCloud から辞書を取得中です。自動で再試行します")
            }
            let peer = try Self.read(file)
            if file.lastPathComponent == filename { previous = peer }
            try merged.merge(peer)
        }
        if merged != previous {
            let data = try JSONEncoder().encode(merged)
            var error: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url.appendingPathComponent(filename), options: .forReplacing,
                                           error: &error) { target in
                result = Result { try data.write(to: target, options: .atomic) }
            }
            if let error { throw error }
            guard let result else { throw AppError("同期用の辞書を書き込めません") }
            try result.get()
        }
        snapshot = merged
    }

    private static func read(_ file: URL) throws -> DictionarySnapshot {
        var error: NSError?
        var result: Result<DictionarySnapshot, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &error) { source in
            result = Result { try JSONDecoder().decode(DictionarySnapshot.self, from: Data(contentsOf: source)) }
        }
        if let error { throw error }
        guard let result else { throw AppError("同期用の辞書を開けません") }
        return try result.get()
    }
}

/// ファイルのダウンロード・読み書きはメインスレッドを止めない。辞書の反映だけをメインで行う。
@MainActor
final class DictionarySync: ObservableObject {
    static let shared = DictionarySync()
    private let key = "dictionarySyncFolder"
    @Published private(set) var folder: DictionaryFolder?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private var timer: Timer?
    private var edits: AnyCancellable?
    private var again = false
    private let defaults = UserDefaults.standard
    private let settings = AppSettings.shared

    private init() {
        if let data = defaults.data(forKey: key) {
            folder = try? JSONDecoder().decode(DictionaryFolder.self, from: data)
            if folder == nil { message = "同期フォルダを選び直してください" }
        }
        edits = settings.$dictionary.dropFirst()
            .debounce(for: .milliseconds(700), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    func connect(_ url: URL) {
        do {
            folder = try DictionaryFolder(url)
            refresh()
        } catch { message = "フォルダを開けません。選び直してください" }
    }

    func disconnect() {
        timer?.invalidate()
        timer = nil
        folder = nil
        defaults.removeObject(forKey: key)
        message = ""
    }

    func refresh() {
        guard var local = folder else { return }
        if busy { again = true; return }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { _ in
                Task { @MainActor in DictionarySync.shared.refresh() }
            }
        }
        let entries = settings.dictionary
        // 端末上の辞書が読めなかった場合に、空の初期値を全削除として送らない。
        if entries.isEmpty, let data = defaults.data(forKey: "dictionary"),
           (try? JSONDecoder().decode([DictionaryEntry].self, from: data)) == nil {
            message = "この端末の辞書を読み込めないため同期を保留しました"
            return
        }
        do {
            try local.stage(entries)
            try save(local)
        } catch { message = error.localizedDescription; return }

        busy = true
        let staged = local
        Task {
            let result = await Task.detached(priority: .utility) {
                var copy = staged
                return Result { try copy.exchange(); return copy }
            }.value
            busy = false
            defer {
                if again { again = false; refresh() }
            }
            guard folder?.writer == staged.writer else { return }
            // 読み込み中にユーザーが編集したときは上書きせず、次の同期で取り込む。
            guard settings.dictionary == entries else { again = true; return }
            do {
                let updated = try result.get()
                guard let snapshot = updated.snapshot else { return }
                let merged = snapshot.entries(preserving: entries)
                if entries != merged {
                    defaults.set(try JSONEncoder().encode(merged), forKey: "dictionary")
                    settings.dictionary = merged
                }
                try save(updated)
                message = "最終確認 " + Date().formatted(date: .omitted, time: .shortened)
            } catch let error as AppError {
                message = error.message
            } catch {
                message = "同期できません。フォルダとファイルを確認してください"
            }
        }
    }

    private func save(_ updated: DictionaryFolder) throws {
        guard folder != updated else { return }
        defaults.set(try JSONEncoder().encode(updated), forKey: key)
        folder = updated
    }
}

struct DictionarySyncView: View {
    @ObservedObject private var sync = DictionarySync.shared
    #if os(iOS)
    let chooseFolder: () -> Void
    #else
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "iCloud Drive で iPhone と同じ辞書用フォルダを選んでください"
        panel.prompt = "同期する"
        if panel.runModal() == .OK, let url = panel.url { sync.connect(url) }
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let folder = sync.folder {
                HStack {
                    Label(folder.name, systemImage: "folder").lineLimit(1)
                    Spacer()
                    Button("今すぐ同期") { sync.refresh() }.disabled(sync.busy)
                    Button("同期を停止") { sync.disconnect() }
                }
                Text(sync.busy ? "同期中…" : sync.message).font(.caption).foregroundStyle(.secondary)
            } else {
                Button(action: chooseFolder) { Label("iCloud Drive で辞書を同期", systemImage: "icloud") }
                Text(sync.message.isEmpty ? "Mac と iPhone で同じ非共有フォルダを選びます。個別登録した語の追加・編集・削除が両方に反映されます。" : sync.message)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(iOS)
        .buttonStyle(.borderless)
        #endif
        .onAppear { sync.refresh() }
    }
}
