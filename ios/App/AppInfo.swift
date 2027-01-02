import Foundation

enum AppInfo {
    #if DEBUG && targetEnvironment(simulator)
    /// マイクの代わりに流す音声ファイル（シミュレータでの試験用）
    static let feedPath = ProcessInfo.processInfo.environment["OILVOICE_FEED"]
    #endif
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let policyURL = URL(string: "https://github.com/hirykawa/oilvoice/blob/main/docs/ios-privacy.md")!
    static let helpURL = URL(string: "https://github.com/hirykawa/oilvoice/blob/main/docs/ios-support.md")!
    static let issueURL = URL(string: "https://github.com/hirykawa/oilvoice/issues/new")!
}
