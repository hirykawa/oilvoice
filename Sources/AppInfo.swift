import Foundation

/// 製品版（io.github.hirykawa.oilvoice）と開発版（io.github.hirykawa.oilvoice.dev）を見分ける。
/// 開発版は設定・キーチェーン・ログ・許可が製品版と別になり、同じ Mac で並べて使える。
enum AppInfo {
    static let releaseBundleID = "io.github.hirykawa.oilvoice"
    static let bundleID = Bundle.main.bundleIdentifier ?? releaseBundleID
    static let isDev = bundleID != releaseBundleID
    static let name = isDev ? "OilVoice Dev" : "OilVoice"
}
