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

    // MARK: 試験・評価用の上書き（環境変数）

    /// マイクの代わりに流す音声ファイル（OILVOICE_FEED）
    static let feedPath = env["OILVOICE_FEED"]
    /// 流す速さ（OILVOICE_FEED_SPEED。1 で実時間）
    static let feedSpeed = env["OILVOICE_FEED_SPEED"].flatMap(Double.init)
    /// 辞書の語彙ブーストを使わない（OILVOICE_NO_DICT=1）
    static let noDictionaryBoost = env["OILVOICE_NO_DICT"] != nil
    /// 辞書の強さ（OILVOICE_ALPHA）
    static let alphaOverride = env["OILVOICE_ALPHA"].flatMap(Double.init)
    /// 語彙ブーストのガード（OILVOICE_GUARD=0 で切る）
    static let guardKeywords = env["OILVOICE_GUARD"] != "0"
    /// 評価・テストでもフォーカスモードを使う（OILVOICE_FOCUS）。既定では使わない：評価の音声は登録した声と別人なので落とされる
    static let focusInTest = env["OILVOICE_FOCUS"] != nil
    /// 起動したらすぐ音声入力を始める（OILVOICE_AUTOSTART）
    static let autoStart = env["OILVOICE_AUTOSTART"] != nil
    /// 音声入力を始めてから、この秒数で確定する（OILVOICE_AUTOCONFIRM）
    static let autoConfirmAfter = env["OILVOICE_AUTOCONFIRM"].flatMap(Double.init)
    /// 起動したら設定画面のこのタブを開く（OILVOICE_OPEN_SETTINGS）
    static let openSettingsTab = env["OILVOICE_OPEN_SETTINGS"].map { Int($0) ?? 0 }
    /// 画像を OCR して拾った語を出す（OILVOICE_SCREEN_DUMP。ScreenContext.dump）
    static let screenDumpPath = env["OILVOICE_SCREEN_DUMP"]
    static let screenDumpLines = env["OILVOICE_SCREEN_LINES"] != nil
    static let screenDumpWavs = env["OILVOICE_SCREEN_WAV"]
    static let screenDumpAlphas = (env["OILVOICE_SCREEN_ALPHA"] ?? "").split(separator: ",").compactMap { Double($0) }
}
