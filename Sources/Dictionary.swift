import Foundation

/// 辞書の1項目。表記と、その読み（カンマ区切り、空なら表記のまま認識させる）
struct DictionaryEntry: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var written: String
    var readings: String
    /// 音声認識の語彙ブーストに使うか（false なら認識後の置換だけ）
    var boost: Bool = true

    var readingList: [String] { readings.listItems() }
}

/// 辞書のライブラリ：参照する JSON ファイル。中身は取り込まず、使うたびにファイルを読む（編集すればそのまま効く）
struct DictionaryLibrary: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var path: String
    var enabled: Bool = true
    var name: String { (path as NSString).lastPathComponent }
}

/// ライブラリのファイルを読む。更新日時が変わっていなければ、前に読んだ結果を使う
enum DictionaryLibraryLoader {
    enum Status: Equatable {
        case ok([DictionaryEntry])
        case missing
        case invalid
    }

    private static let lock = NSLock()
    private static var cache: [String: (modified: Date, size: Int, entries: [DictionaryEntry])] = [:]

    static func load(_ path: String) -> Status {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date else { return .missing }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? -1
        lock.lock(); defer { lock.unlock() }
        if let c = cache[path], c.modified == modified, c.size == size { return .ok(c.entries) }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let entries = DictionaryTransfer.parse(text) else {
            cache[path] = nil
            return .invalid
        }
        cache[path] = (modified, size, entries)
        return .ok(entries)
    }
}

extension Array where Element == DictionaryEntry {
    /// add を重ねた辞書：表記が同じ項目は読みと boost を add のものにし、ない項目は後ろに足す
    func merging(_ add: [DictionaryEntry]) -> [DictionaryEntry] {
        var out = self
        var index: [String: Int] = [:]
        for (i, e) in out.enumerated() where index[e.written] == nil { index[e.written] = i }
        for e in add {
            if let i = index[e.written] {
                out[i].readings = e.readings
                out[i].boost = e.boost
            } else {
                index[e.written] = out.count
                out.append(e)
            }
        }
        return out
    }

    /// Haas のカスタム語彙（`表記=読み,読み` を1行ずつ）
    var keywordsString: String {
        filter { $0.boost && !$0.written.isEmpty }.map { e in
            let r = e.readingList
            return r.isEmpty ? e.written : "\(e.written)=\(r.joined(separator: ","))"
        }.joined(separator: "\n")
    }
}
