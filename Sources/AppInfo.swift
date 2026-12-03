import Foundation

/// 製品版（io.github.hirykawa.oilvoice）と開発版（io.github.hirykawa.oilvoice.dev）を見分ける。
/// 開発版は設定・キーチェーン・ログ・許可が製品版と別になり、同じ Mac で並べて使える。
enum AppInfo {
    static let releaseBundleID = "io.github.hirykawa.oilvoice"
    static let bundleID = Bundle.main.bundleIdentifier ?? releaseBundleID
    static let isDev = bundleID != releaseBundleID
    static let name = isDev ? "OilVoice Dev" : "OilVoice"

    private static let env = ProcessInfo.processInfo.environment
    /// 精度の評価（OILVOICE_EVAL=<フォルダ>）。音声ファイルを順に流して CER を出し、終わったら終了する
    static let evalDirectory = env["OILVOICE_EVAL"]
    /// マイクの代わりに音声ファイルを流すテストか（パネルを出さない・キーを監視しない・入力欄に貼らない）
    static let isTestMode = env["OILVOICE_FEED"] != nil || evalDirectory != nil
}
