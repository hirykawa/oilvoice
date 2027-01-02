import Foundation

/// 本体だけが書き込み、キーボードは「話す」のたびに読み直す。辞書や設定の同期対象にはしない。
struct FocusVoice: Codable {
    let embedding: [Float]
    let date: Date
    var enabled: Bool

    private static func file(create: Bool = false) throws -> URL {
        guard let shared = Link.container else { throw AppError("キーボードとの共有領域を開けません") }
        var dir = shared.appendingPathComponent("Focus", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
        }
        return dir.appendingPathComponent("haas-v1.5.voice")
    }

    private func validate() throws {
        let norm = embedding.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard embedding.count == 192, abs(norm - 1) <= 0.001 else {
            throw AppError("声紋を確認できません。声を登録し直してください。")
        }
    }

    static func read() throws -> Self? {
        do {
            let voice = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file()))
            try voice.validate()
            return voice
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func save() throws {
        try validate()
        try JSONEncoder().encode(self).write(to: Self.file(create: true), options: [.atomic, .completeFileProtection])
    }

    static func remove() throws {
        do { try FileManager.default.removeItem(at: file()) }
        catch CocoaError.fileNoSuchFile {}
    }
}
