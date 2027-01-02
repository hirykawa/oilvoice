import Foundation
import HaasCoreML

/// モデル・辞書・設定・計測値の共有先。認識中の文字や録音は渡さない。
enum Link {
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "OilVoiceAppGroup") as? String ?? ""
    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    static let modelVersionKey = "speechModelGeneration"
    static let modelFolder = "Haas-ja-v1.5-int8"
    static var keyboardModel: URL? {
        container?.appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(modelFolder, isDirectory: true)
    }

    static let defaults = UserDefaults(suiteName: appGroup)
    /// キーボードがフルアクセス付きで動いたことがあるか（本体の案内に使う）
    static let fullAccessKey = "keyboardHasFullAccess"
}

/// キーボード内での認識に必要な設定だけを App Group に渡す。
struct KeyboardPreferences: Codable {
    var effectiveDictionary: [DictionaryEntry] = []
    var transcriptMode: TranscriptMode = .intended
    var removeFillers = true
    var addFinalPeriod = false
    var autoSendEnabled: Bool { false }
    var autoSendPhraseList: [String] { [] }

    /// `表記=読み,読み` の行を語彙にする。使えない行があっても、残りは使う
    var vocabulary: Vocabulary? {
        let keywords = effectiveDictionary.keywordsString
        let lines = keywords.split(separator: "\n").map(String.init).filter { (try? Vocabulary.parse([$0])) != nil }
        guard !lines.isEmpty else { return nil }
        return try? Vocabulary.parse(lines)
    }

    private static let key = "keyboardPreferences"
    func save() {
        if let data = try? JSONEncoder().encode(self) { Link.defaults?.set(data, forKey: Self.key) }
    }

    static func read() -> Self {
        guard let data = Link.defaults?.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }
}

/// キーボード単体の計測値。音声・認識結果・入力先は保存しない。
struct KeyboardSpeed: Codable {
    var date = Date()
    var audio = 0.0
    var wait = 0.0
    var load = 0.0
    var reused = false
    // 旧版の記録も読めるように追加項目は省略可能にする。
    var prewarmed: Bool?
    var modelRead: Double?
    var encoderPreparation: Double?
    var speedProbe: Double?
    var savedDecision: Bool?
    var streaming: Bool?
    var focused: Bool?
    var firstText: Double?
    var error: String?

    private static let key = "keyboardSpeeds"
    static func records() -> [Self] {
        guard let data = Link.defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    func save() {
        let recent = ([self] + Self.records()).prefix(30)
        if let data = try? JSONEncoder().encode(Array(recent)) { Link.defaults?.set(data, forKey: Self.key) }
    }
}
