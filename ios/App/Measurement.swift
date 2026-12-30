import UIKit

/// 1 回の音声入力にかかった時間。文字も音も残さない。機種と iOS の版による違いを確かめるのに使う
struct SpeedRecord: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var engine: String
    /// 話した長さと、「入力」を押してから文字ができるまで（秒）
    var audio: Double
    var wait: Double
    /// 旧版で保存した本体の記録を表示するための区分
    var background: Bool
    var error: String?

    var keyboard: KeyboardSpeed?

    private static let key = "speedRecords"

    private static func appRecords() -> [SpeedRecord] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SpeedRecord].self, from: $0) } ?? []
    }

    static func load() -> [SpeedRecord] {
        let keyboard = KeyboardSpeed.records().map {
            SpeedRecord(date: $0.date, engine: "coreML", audio: $0.audio, wait: $0.wait,
                        background: false, error: $0.error, keyboard: $0)
        }
        return Array((appRecords() + keyboard).sorted { $0.date > $1.date }.prefix(30))
    }

    /// 機種の識別名（iPhone17,3 など）と iOS の版
    static let device: String = {
        var u = utsname()
        uname(&u)
        let name = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(name) / iOS \(UIDevice.current.systemVersion)"
    }()
}
