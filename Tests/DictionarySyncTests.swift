import Combine
import Foundation

// 実際の設定・マイク・辞書には触れず、2 台分を一時フォルダで試す。
final class AppSettings {
    static let shared = AppSettings()
    @Published var dictionary = [DictionaryEntry]()
}

@main
enum DictionarySyncTests {
    static func main() throws {
        let prod = "io.github.hirykawa.oilvoice"
        for id in [prod, prod + ".ios", prod + ".dev"] {
            precondition(DictionaryCloud.initiallyEnabled(saved: nil, bundleID: id) == (id != prod + ".dev"))
            precondition(!DictionaryCloud.initiallyEnabled(saved: false, bundleID: id))
            precondition(DictionaryCloud.initiallyEnabled(saved: true, bundleID: id))
        }
        print("PASS Mac 製品版と iPhone の初期オン・Dev の初期オフ・手動設定の優先")
        let fm = FileManager.default
        let container = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: container, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: container) }
        let url = try DictionaryCloud.documents(in: container)
        let again = try DictionaryCloud.documents(in: container)
        precondition(url == again && url.lastPathComponent == "Documents")
        let identity = try DictionaryCloud.archive("test" as NSString)
        precondition(DictionaryCloud.sameAccount(identity, "test" as NSString))
        precondition(!DictionaryCloud.sameAccount(identity, "other" as NSString))
        print("PASS 専用領域の自動作成・再利用・アカウントの判定")

        var mac = DictionaryFolder(), phone = DictionaryFolder()
        var a = [DictionaryEntry(written: "共通", readings: "読みA", boost: false),
                 DictionaryEntry(written: "Mac", readings: "マック")]
        var b = [DictionaryEntry(written: "共通", readings: "読みB"),
                 DictionaryEntry(written: "iOS", readings: "アイオーエス")]
        let macID = a[0].id
        func sync(_ folder: inout DictionaryFolder, _ entries: inout [DictionaryEntry]) throws {
            try folder.stage(entries)
            try folder.exchange(in: url)
            entries = folder.snapshot!.entries(preserving: entries)
        }
        try sync(&mac, &a)
        try sync(&phone, &b)
        try sync(&mac, &a)
        precondition(mac.snapshot == phone.snapshot && a.count == 3 && b.count == 3)
        precondition(a[0].id == macID && a[0].boost && Set(a[0].readingList) == ["読みA", "読みB"])
        let files = try fm.contentsOfDirectory(atPath: url.path)
        precondition(files.count == 2)
        print("PASS 初回統合・読みの統合・行 ID の保持")

        a.removeAll { $0.written == "iOS" }
        a[0].boost = false
        b[1].readings = "別の読み"
        b.append(DictionaryEntry(written: "追加", readings: "ついか"))
        try phone.stage(b)
        try mac.stage(a)
        try mac.exchange(in: url)
        try phone.exchange(in: url)
        b = phone.snapshot!.entries(preserving: b)
        try sync(&mac, &a)
        precondition(mac.snapshot == phone.snapshot && !a[0].boost)
        precondition(a.contains { $0.written == "追加" } && !a.contains { $0.written == "iOS" })
        print("PASS オフラインの別々の編集・同じ語の競合・削除・追加")

        let saved = try JSONEncoder().encode(mac)
        var legacy = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        legacy["bookmark"] = Data("old folder".utf8).base64EncodedString()
        legacy["name"] = "旧フォルダ"
        let oldData = try JSONSerialization.data(withJSONObject: legacy)
        let migrated = try DictionaryFolder.restore(current: nil, legacy: oldData)
        precondition(migrated == mac)
        let current = try DictionaryFolder.restore(current: saved, legacy: Data("invalid".utf8))
        precondition(current == mac)
        var aborted = DictionaryFolder()
        try aborted.stage(a)
        do {
            try aborted.exchange(in: url) { throw CancellationError() }
            fatalError("停止後の書き込み")
        } catch is CancellationError {}
        let afterCancel = try fm.contentsOfDirectory(atPath: url.path)
        precondition(Set(afterCancel) == Set(files))
        print("PASS 旧版の引き継ぎ・同期停止時の書き込み防止")
        mac = try JSONDecoder().decode(DictionaryFolder.self, from: saved)
        a[0].written = "変更後"
        try sync(&mac, &a)
        try sync(&phone, &b)
        precondition(mac.snapshot == phone.snapshot && b.contains { $0.written == "変更後" && !$0.boost })
        precondition(!b.contains { $0.written == "共通" })
        b.removeAll()
        try sync(&phone, &b)
        try sync(&mac, &a)
        precondition(a.isEmpty)
        for file in files {
            let json = try String(contentsOf: url.appendingPathComponent(file), encoding: .utf8)
            precondition(!json.contains("変更後") && !json.contains("マック"))
        }
        a.append(DictionaryEntry(written: "Mac", readings: "まっく"))
        try sync(&mac, &a)
        try sync(&phone, &b)
        precondition(b.count == 1 && b[0].readings == "まっく")
        print("PASS 再起動・表記変更・全削除・再登録")

        let old = mac.snapshot
        let broken = url.appendingPathComponent("OilVoice-Dictionary-\(UUID().uuidString).json")
        try Data("broken".utf8).write(to: broken)
        do { try mac.exchange(in: url); fatalError("破損ファイルを無視した") } catch is DecodingError {}
        precondition(mac.snapshot == old)
        do { try mac.stage([DictionaryEntry(written: "", readings: "")]); fatalError() } catch is AppError {}
        precondition(mac.snapshot == old)
        print("PASS 不正な辞書・編集中の空欄から既存データを保護")
    }
}
