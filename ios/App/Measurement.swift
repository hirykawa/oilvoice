import UIKit

/// 1 回の音声入力にかかった時間。文字も音も残さない。機種と iOS の版による違いを確かめるのに使う
struct SpeedRecord: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var engine: String
    /// 話した長さと、「入力」を押してから文字ができるまで（秒）
    var audio: Double
    var wait: Double
    /// ほかのアプリを使っている間（キーボードから）の認識か
    var background: Bool
    var error: String?

    private static let key = "speedRecords"

    static func load() -> [SpeedRecord] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SpeedRecord].self, from: $0) } ?? []
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(([self] + Self.load()).prefix(30))), forKey: Self.key)
    }

    /// 機種の識別名（iPhone17,3 など）と iOS の版
    static let device: String = {
        var u = utsname()
        uname(&u)
        let name = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(name) / iOS \(UIDevice.current.systemVersion)"
    }()
}
