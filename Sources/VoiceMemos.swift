import AppKit
import SQLite3

/// Mac の「ボイスメモ」の録音を読む。
/// 録音のフォルダは macOS が守っているので、一覧を読むにはフルディスクアクセスの許可が要る。
/// （ボイスメモのアプリから録音をドラッグするだけなら許可は要らない → AudioDropView）
enum VoiceMemos {
    struct Memo {
        let url: URL
        let title: String
        let date: Date?
        let duration: Double?

        var menuTitle: String {
            var parts = [title]
            if let date { parts.append(Self.dateFormatter.string(from: date)) }
            if let duration, duration > 0 { parts.append(FileTranscriber.clock(duration, ms: false)) }
            return parts.joined(separator: "　")
        }

        private static let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "ja_JP")
            f.dateFormat = "M/d HH:mm"
            return f
        }()
    }

    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings")

    private static let audioExtensions: Set<String> = ["m4a", "qta", "caf", "wav", "aac", "mp4", "mov"]

    /// 録音のフォルダを読めるか（フルディスクアクセスが許可されているか）
    static var hasAccess: Bool { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    /// 新しい順に録音を返す。読めないときは空
    static func recent(limit: Int) -> [Memo] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        let db = readDatabase()
        let memos = files
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .filter { !db.deleted.contains($0.lastPathComponent) }
            .map { url -> Memo in
                let info = db.info[url.lastPathComponent]
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                let title = (info?.title).flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
                return Memo(url: url, title: title, date: info?.date ?? modified, duration: info?.duration)
            }
        return Array(memos.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(limit))
    }

    // MARK: - ボイスメモのデータベース（題名・日時・長さ）

    private struct Info { let title: String?; let date: Date?; let duration: Double? }

    /// CloudRecordings.db から題名などを読む。列の名前は macOS の版で変わるので、あるものだけを使う。
    /// 読めなくてもファイル名と更新日時で一覧は出せる
    private static func readDatabase() -> (info: [String: Info], deleted: Set<String>) {
        let path = folder.appendingPathComponent("CloudRecordings.db").path
        var db: OpaquePointer?
        // 通常の読み取りで開けなければ、ロックを取らない読み取り（immutable）で開き直す
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
            sqlite3_close(db); db = nil
            let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                sqlite3_close(db); return ([:], [])
            }
        }
        defer { sqlite3_close(db) }

        var columns = Set<String>()
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(ZCLOUDRECORDING)", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                if let c = sqlite3_column_text(st, 1) { columns.insert(String(cString: c)) }
            }
        }
        sqlite3_finalize(st)
        guard columns.contains("ZPATH") else {
            DebugLog.log("voice memos: no ZPATH column (\(columns.sorted().joined(separator: ",")))")
            return ([:], [])
        }
        func col(_ names: String...) -> String { names.first(where: columns.contains) ?? "NULL" }
        let sql = "SELECT ZPATH, \(col("ZCUSTOMLABEL", "ZENCRYPTEDTITLE")), \(col("ZDATE")), \(col("ZDURATION")), \(col("ZEVICTIONDATE")) FROM ZCLOUDRECORDING"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return ([:], []) }
        defer { sqlite3_finalize(st) }

        var info: [String: Info] = [:]
        var deleted = Set<String>()
        while sqlite3_step(st) == SQLITE_ROW {
            guard let p = sqlite3_column_text(st, 0) else { continue }
            // ZPATH はファイル名だけのことも、フルパスのこともある
            let name = (String(cString: p) as NSString).lastPathComponent
            // 「最近削除した項目」に入っているもの
            if sqlite3_column_type(st, 4) != SQLITE_NULL { deleted.insert(name); continue }
            let title = sqlite3_column_text(st, 1).map { String(cString: $0) }
            // Core Data の日時は 2001-01-01 からの秒数
            let date = sqlite3_column_type(st, 2) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(st, 2))
            let duration = sqlite3_column_type(st, 3) == SQLITE_NULL ? nil : sqlite3_column_double(st, 3)
            info[name] = Info(title: title, date: date, duration: duration)
        }
        return (info, deleted)
    }
}

/// 音声ファイルのドロップを受ける。Finder からのファイルと、
/// ボイスメモなど「ファイルを約束して渡す」アプリからのドラッグ（file promise）の両方に対応する。
enum AudioDrop {
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    static func canAccept(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSFilePromiseReceiver.self],
                                              options: [.urlReadingFileURLsOnly: true])
    }

    /// ドロップされたものから最初の 1 ファイルを取り出し、メインスレッドで handler に渡す
    static func receive(_ info: NSDraggingInfo, handler: @escaping (URL) -> Void) -> Bool {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first {
            handler(url)
            return true
        }
        if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           let r = receivers.first {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("OilVoice-drops/\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var delivered = false
            r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: queue) { url, error in
                if let error { DebugLog.log("drop promise failed: \(error.localizedDescription)"); return }
                guard !delivered else { return }
                delivered = true
                DispatchQueue.main.async { handler(url) }
            }
            return true
        }
        return false
    }
}

/// SwiftUI の中に置くドロップ先（file promise も受けるため AppKit で作る）
final class AudioDropNSView: NSView {
    var onDrop: ((URL) -> Void)?
    var onTargeted: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(AudioDrop.types)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard AudioDrop.canAccept(sender) else { return [] }
        onTargeted?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onTargeted?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargeted?(false)
        return AudioDrop.receive(sender) { [weak self] in self?.onDrop?($0) }
    }
}
