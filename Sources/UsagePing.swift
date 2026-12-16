import AppKit
import CryptoKit

/// 使っている台数を数えるための、匿名の利用通知。1 日 1 回、TelemetryDeck に送る。
/// 送るのは「この Mac 用のランダムな ID のハッシュ」と「アプリの版」だけ。
/// 話した内容・入力した文字・画面の語・辞書・名前やメールアドレスは送らない。
/// 設定 › 一般 › 利用状況 で止められる。開発版とテストモードでは送らない。
@MainActor
final class UsagePing {
    static let shared = UsagePing()

    /// TelemetryDeck のアプリ ID と名前空間。空なら送らない
    nonisolated static let appID = "367407F3-B4CB-4DDF-A69C-072C06FED7B3"
    nonisolated static let namespace = "com.cobuild"
    nonisolated static var endpoint: String { "https://nom.telemetrydeck.com/v3/\(namespace)/" }

    private let d = UserDefaults.standard
    private var timer: Timer?
    private var sending = false

    /// 起動時に呼ぶ。少し待ってから送り、その後も 1 日 1 回送る。
    func start() {
        guard !AppInfo.isDev, !Self.appID.isEmpty, !Self.namespace.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.tick() }
        timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard !sending else { return }
        // 最初の 1 回の前に、何を送るかを知らせる。その場で止められる
        if !d.bool(forKey: "usageNoticeShown") {
            d.set(true, forKey: "usageNoticeShown")
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "匿名の利用状況を送ります"
            a.informativeText = """
            OilVoice を使っている台数を知るために、1 日 1 回、この Mac 用のランダムな ID とアプリの版（\(Updater.currentVersion)）だけを TelemetryDeck に送ります。
            話した内容・入力した文字・画面の文字・辞書は送りません。
            「設定 › 一般 › 利用状況」でいつでも止められます。
            """
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "送らない")
            if a.runModal() == .alertSecondButtonReturn { AppSettings.shared.sendUsagePing = false }
        }
        guard AppSettings.shared.sendUsagePing else { return }
        let last = d.object(forKey: "usageLastPing") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 20 * 3600 else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                try await Self.send(clientUser: installHash())
                d.set(Date(), forKey: "usageLastPing")
                DebugLog.log("usage ping sent")
            } catch {
                DebugLog.log("usage ping failed: \(error.localizedDescription)")
            }
        }
    }

    /// この Mac（のこのユーザー）用のランダムな ID を SHA-256 にしたもの。ID は他の何にも結び付かない
    private func installHash() -> String {
        var id = d.string(forKey: "usageInstallID") ?? ""
        if id.isEmpty {
            id = UUID().uuidString
            d.set(id, forKey: "usageInstallID")
        }
        return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func send(clientUser: String) async throws {
        guard let url = URL(string: endpoint) else { throw AppError("利用通知の送り先が正しくありません") }
        let event: [String: Any] = [
            "appID": appID,
            "clientUser": clientUser,
            "receivedAt": ISO8601DateFormatter().string(from: Date()),
            "type": "App.dailyPing",
            "isTestMode": "false",
            "TelemetryDeck.AppInfo.version": Updater.currentVersion,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [event])
        req.timeoutInterval = 20
        let (_, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AppError("HTTP \(code)") }
    }
}
