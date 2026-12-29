import Foundation

/// Mac 版の AppInfo と同じ名前で、共有しているコード（ログ・モデル管理など）から使う
enum AppInfo {
    #if DEBUG
    static let isDev = true
    /// マイクの代わりに流す音声ファイル（シミュレータでの試験用）
    static let feedPath = ProcessInfo.processInfo.environment["OILVOICE_FEED"]
    #else
    static let isDev = false
    static let feedPath: String? = nil
    #endif
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let keyboardBundleID = (Bundle.main.bundleIdentifier ?? "") + ".keyboard"
}
