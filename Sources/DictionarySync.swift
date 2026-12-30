import Combine
import CryptoKit
import Foundation
import SwiftUI
#if os(macOS)
import Security
#endif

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
    var snapshot: DictionarySnapshot?
    var identity: Data?

    init() { writer = UUID() }

    // 旧版のブックマークやフォルダ名は参照せず、端末の変更履歴を引き継ぐ。
    static func restore(current: Data?, legacy: Data?) throws -> Self {
        guard let data = current ?? legacy else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    mutating func stage(_ entries: [DictionaryEntry]) throws {
        var merged = snapshot ?? DictionarySnapshot()
        try merged.update(from: entries, writer: writer, initial: snapshot == nil)
        snapshot = merged
    }

    mutating func exchange(in url: URL, beforeWrite: () throws -> Void = {}) throws {
        guard var merged = snapshot else { return }
        let prefix = "OilVoice-Dictionary-"
        let filename = prefix + writer.uuidString + ".json"
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey])
        var previous: DictionarySnapshot?
        for item in files {
            // 未取得の iCloud ファイルは .<元の名前>.icloud として列挙される場合もある。
            let name = item.lastPathComponent
            if name.hasPrefix("." + prefix), name.hasSuffix(".json.icloud") {
                let original = String(name.dropFirst().dropLast(".icloud".count))
                try FileManager.default.startDownloadingUbiquitousItem(at: url.appendingPathComponent(original))
                throw AppError("iCloud から辞書を取得中です。自動で再試行します")
            }
            guard name.hasPrefix(prefix), item.pathExtension == "json" else { continue }
            let file = item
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
                result = Result {
                    try beforeWrite()
                    try data.write(to: target, options: .atomic)
                }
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

/// Apple Account が変わったら、元のアカウントの辞書を自動で送らない。
struct DictionaryCloud {
    static let containerID = "iCloud.io.github.hirykawa.oilvoice"

    static func initiallyEnabled(saved: Bool?, bundleID: String?) -> Bool {
        saved ?? (bundleID == "io.github.hirykawa.oilvoice" || bundleID == "io.github.hirykawa.oilvoice.ios")
    }

    static let supported: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-container-identifiers" as CFString, nil) as? [String]
        else { return false }
        return containers.contains(containerID)
        #else
        return true
        #endif
    }()

    static func documents(in container: URL) throws -> URL {
        let directory = container.appendingPathComponent("Documents", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw AppError("辞書の保存先を確認できません")
        }
        return directory
    }

    static func archive(_ token: NSObjectProtocol) throws -> Data {
        // ubiquityIdentityToken が保証するのは NSCoding。非対応の型に NSSecureCoding を要求しない。
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
    }

    static func sameAccount(_ data: Data, _ token: NSObjectProtocol) -> Bool {
        // 安全に復元できない型の場合は、保存済みデータを展開せず照合する。
        guard token is NSSecureCoding else { return (try? archive(token)) == data }
        let types: [AnyClass] = [type(of: token as AnyObject), NSString.self, NSData.self, NSUUID.self]
        guard let saved = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: types, from: data) else { return false }
        return token.isEqual(saved)
    }

    static func checkAccount(_ identity: Data) throws {
        try Task.checkCancellation()
        guard let token = FileManager.default.ubiquityIdentityToken, sameAccount(identity, token) else {
            throw AppError("iCloud のアカウントを確認してください")
        }
    }

    static func sync(_ local: DictionaryFolder, identity: Data) throws -> DictionaryFolder {
        try checkAccount(identity)
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else {
            throw AppError("iCloud Drive の OilVoice を開けません。iCloud の設定を確認してください")
        }
        try checkAccount(identity)
        let directory = try documents(in: container)
        var updated = local
        try updated.exchange(in: directory) { try checkAccount(identity) }
        return updated
    }
}

/// ファイルの読み書きはバックグラウンドで行い、辞書の反映だけをメインで行う。
@MainActor
final class DictionarySync: ObservableObject {
    static let shared = DictionarySync()
    private let key = "dictionaryCloudState"
    private let enabledKey = "dictionaryCloudEnabled"
    @Published private(set) var enabled: Bool
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private var timer: Timer?
    private var observations = Set<AnyCancellable>()
    private var again = false
    private var operation: Task<DictionaryFolder, Error>?
    private var generation = 0
    private let defaults = UserDefaults.standard
    private let settings = AppSettings.shared

    private init() {
        enabled = DictionaryCloud.supported && DictionaryCloud.initiallyEnabled(
            saved: defaults.object(forKey: enabledKey) as? Bool, bundleID: Bundle.main.bundleIdentifier)
        settings.$dictionary.dropFirst()
            .debounce(for: .milliseconds(700), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.stop()
                self?.refresh()
            }
            .store(in: &observations)
    }

    private func stop() {
        generation += 1
        operation?.cancel()
        operation = nil
        busy = false
        again = false
        timer?.invalidate()
        timer = nil
    }

    func setEnabled(_ value: Bool) {
        stop()
        enabled = value
        defaults.set(value, forKey: enabledKey)
        message = ""
        if value {
            // アカウント変更後に明示的に再開したときは、端末に残る語から初回統合する。
            if let token = FileManager.default.ubiquityIdentityToken, let data = defaults.data(forKey: key),
               let owner = (try? JSONDecoder().decode(DictionaryFolder.self, from: data))?.identity,
               !DictionaryCloud.sameAccount(owner, token) {
                defaults.removeObject(forKey: key)
            }
            refresh()
        }
    }

    func refresh() {
        guard enabled, DictionaryCloud.supported else { return }
        if busy { again = true; return }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { _ in
                Task { @MainActor in DictionarySync.shared.refresh() }
            }
        }
        guard let token = FileManager.default.ubiquityIdentityToken else {
            message = "iCloud Drive が利用できません。端末の辞書はそのまま使えます。"
            return
        }
        let entries = settings.dictionary
        if entries.isEmpty, let data = defaults.data(forKey: "dictionary"),
           (try? JSONDecoder().decode([DictionaryEntry].self, from: data)) == nil {
            message = "端末の辞書を読み込めないため同期を保留しました"
            return
        }

        let staged: DictionaryFolder
        let identity: Data
        do {
            let saved = defaults.data(forKey: key)
            let previousState = try DictionaryFolder.restore(current: saved, legacy: defaults.data(forKey: "dictionarySyncFolder"))
            var local = previousState
            if let previous = local.identity, !DictionaryCloud.sameAccount(previous, token) {
                setEnabled(false)
                message = "Apple Account が変わったため同期を停止しました。オンにすると、この端末の辞書を新しいアカウントと統合します。"
                return
            }
            identity = try local.identity ?? DictionaryCloud.archive(token)
            local.identity = identity
            try local.stage(entries)
            if saved == nil || local != previousState { try save(local) }
            staged = local
        } catch {
            message = (error as? AppError)?.message ?? "同期情報を読み込めないため、辞書の同期を保留しました"
            return
        }

        busy = true
        let current = generation
        let task = Task.detached(priority: .utility) { try DictionaryCloud.sync(staged, identity: identity) }
        operation = task
        Task {
            let result = await task.result
            guard generation == current, enabled else { return }
            operation = nil
            busy = false
            defer {
                if again { again = false; refresh() }
            }
            guard let token = FileManager.default.ubiquityIdentityToken, DictionaryCloud.sameAccount(identity, token),
                  settings.dictionary == entries else { again = true; return }
            do {
                let updated = try result.get()
                guard let snapshot = updated.snapshot else { return }
                let merged = snapshot.entries(preserving: entries)
                if entries != merged {
                    defaults.set(try JSONEncoder().encode(merged), forKey: "dictionary")
                    settings.dictionary = merged
                }
                if updated != staged { try save(updated) }
                message = "最終確認 " + Date().formatted(date: .omitted, time: .shortened)
            } catch let error as AppError {
                message = error.message
            } catch {
                message = "iCloud と同期できません。自動で再試行します。"
            }
        }
    }

    private func save(_ updated: DictionaryFolder) throws {
        defaults.set(try JSONEncoder().encode(updated), forKey: key)
    }
}

struct DictionarySyncView: View {
    @ObservedObject private var sync = DictionarySync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { sync.enabled }, set: { sync.setEnabled($0) })) {
                Label("iCloudで辞書を同期", systemImage: "icloud")
            }
            .toggleStyle(.switch)
            .disabled(!DictionaryCloud.supported)
            .accessibilityIdentifier("dictionaryCloudToggle")
            if !DictionaryCloud.supported {
                Text("このビルドでは iCloud を利用できません。iCloud 対応の署名が必要です。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("同じ Apple Account の Mac と iPhone で、個別登録した語の追加・変更・削除を共有します。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if DictionaryCloud.supported && (sync.enabled || !sync.message.isEmpty) {
                HStack {
                    Text(sync.busy ? "同期中…" : sync.message)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if sync.enabled {
                        Spacer()
                        Button("今すぐ同期") { sync.refresh() }.disabled(sync.busy)
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .onAppear { sync.refresh() }
    }
}
