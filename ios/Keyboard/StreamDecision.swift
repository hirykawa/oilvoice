import Foundation

/// 端末内の直近の速度判定。音声や辞書は保存しない。
struct StreamDecision: Codable {
    private let configuration: String
    private let measuredAt: Date
    private let streaming: Bool

    init(configuration: String, streaming: Bool, now: Date = Date()) {
        self.configuration = configuration
        self.streaming = streaming
        measuredAt = now
    }

    func result(for configuration: String, now: Date = Date()) -> Bool? {
        // 一時的な負荷で遅かった端末は早めに判定し直す。
        let lifetime: TimeInterval = streaming ? 7 * 24 * 3600 : 600
        guard self.configuration == configuration,
              (0..<lifetime).contains(now.timeIntervalSince(measuredAt)) else { return nil }
        return streaming
    }

    static func configuration(folder: String, version: String?, right: Int) -> String {
        var hardware = utsname()
        uname(&hardware)
        let machine = withUnsafeBytes(of: &hardware.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return "v1/\(machine)/\(os)/\(folder)/\(version ?? "legacy")/\(right)"
    }

    private static let key = "keyboardStreamDecision"
    static func read(for configuration: String) -> Bool? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decision = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return decision.result(for: configuration)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
