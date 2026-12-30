import Foundation

enum AppInfo {
    #if DEBUG && targetEnvironment(simulator)
    /// マイクの代わりに流す音声ファイル（シミュレータでの試験用）
    static let feedPath = ProcessInfo.processInfo.environment["OILVOICE_FEED"]
    #endif
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let keyboardBundleID = (Bundle.main.bundleIdentifier ?? "") + ".keyboard"
}
