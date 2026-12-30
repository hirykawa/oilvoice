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
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: url) }

        var mac = try DictionaryFolder(url), phone = try DictionaryFolder(url)
        var a = [DictionaryEntry(written: "共通", readings: "読みA", boost: false),
                 DictionaryEntry(written: "Mac", readings: "マック")]
        var b = [DictionaryEntry(written: "共通", readings: "読みB"),
                 DictionaryEntry(written: "iOS", readings: "アイオーエス")]
        let macID = a[0].id
        func sync(_ folder: inout DictionaryFolder, _ entries: inout [DictionaryEntry]) throws {
            try folder.stage(entries)
            try folder.exchange()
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
        try mac.exchange()
        try phone.exchange()
        b = phone.snapshot!.entries(preserving: b)
        try sync(&mac, &a)
        precondition(mac.snapshot == phone.snapshot && !a[0].boost)
        precondition(a.contains { $0.written == "追加" } && !a.contains { $0.written == "iOS" })
        print("PASS オフラインの別々の編集・同じ語の競合・削除・追加")

        let saved = try JSONEncoder().encode(mac)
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
        do { try mac.exchange(); fatalError("破損ファイルを無視した") } catch is DecodingError {}
        precondition(mac.snapshot == old)
        do { try mac.stage([DictionaryEntry(written: "", readings: "")]); fatalError() } catch is AppError {}
        precondition(mac.snapshot == old)
        print("PASS 不正な辞書・編集中の空欄から既存データを保護")
    }
}
