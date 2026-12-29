import Foundation

/// 本体アプリとキーボードの受け渡し。
///
/// iOS のキーボード拡張は、マイクを使えず、メモリも数十 MB しか使えないので認識モデルを載せられない。
/// そこで録音と認識は本体アプリがバックグラウンドで行い、キーボードは操作と入力だけを受け持つ。
/// - キーボード → 本体：Darwin 通知（名前だけで中身はない）
/// - 本体 → キーボード：App Group の state.json に書いて、Darwin 通知で知らせる
enum Link {
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "OilVoiceAppGroup") as? String ?? ""
    static let scheme = "oilvoice"
    /// 本体を開いて、そのまま話し始める
    static let startURL = URL(string: "\(scheme)://start")!

    enum Signal: String, CaseIterable {
        /// キーボードからの操作
        case start, stop, cancel
        /// 文字を入力し終えた（本体は残していた文字を消す）
        case consumed
        /// 本体の状態が変わった
        case state
        var name: String { "\(Link.appGroup).\(rawValue)" }
    }

    static let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    static let defaults = UserDefaults(suiteName: appGroup)
    /// キーボードがフルアクセス付きで動いたことがあるか（本体の案内に使う）
    static let fullAccessKey = "keyboardHasFullAccess"

    static func post(_ s: Signal) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(s.name as CFString), nil, nil, true)
    }
}

/// 本体アプリの今の状態。キーボードはこれだけを見て表示を決める
struct LinkState: Codable, Equatable {
    enum Phase: String, Codable {
        /// マイクを開いていない（話すには本体を開く必要がある）
        case off
        /// マイクを開いて待っている（キーボードからすぐ話し始められる）
        case ready
        case listening
        case finishing
    }

    struct Result: Codable, Equatable {
        var id: UUID
        var text: String
    }

    var phase: Phase = .off
    var fixed = ""
    var partial = ""
    var level: Float = 0
    /// 直前の音声入力の文字。入力されるか、次を話し始めるか、待機が終わると消える
    var result: Result?
    var error: String?
    /// 本体が動いている間は 1 秒ごとに進む。止まっていたら本体は終了したとみなす
    var updatedAt = Date.distantPast

    private static let staleAfter: TimeInterval = 4
    private static var url: URL? { Link.container?.appendingPathComponent("state.json") }

    static func read() -> LinkState {
        guard let url, let data = try? Data(contentsOf: url),
              var s = try? JSONDecoder().decode(LinkState.self, from: data) else { return LinkState() }
        if s.phase != .off, Date().timeIntervalSince(s.updatedAt) > staleAfter {
            s.phase = .off
            s.fixed = ""; s.partial = ""; s.level = 0
        }
        return s
    }

    func write() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        // ロック中でも待機を続けられるように、最初のロック解除の後は読み書きできる保護にする
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Link.post(.state)
    }
}

/// Darwin 通知を受け取る（メインスレッドで呼ぶ）。持っている間だけ有効
final class LinkObserver {
    private let handler: (Link.Signal) -> Void

    init(_ signals: [Link.Signal], handler: @escaping (Link.Signal) -> Void) {
        self.handler = handler
        for s in signals {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, name, _, _ in
                    guard let observer, let name = name?.rawValue as String? else { return }
                    let me = Unmanaged<LinkObserver>.fromOpaque(observer).takeUnretainedValue()
                    guard let signal = Link.Signal.allCases.first(where: { $0.name == name }) else { return }
                    DispatchQueue.main.async { me.handler(signal) }
                },
                s.name as CFString, nil, .deliverImmediately)
        }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                                Unmanaged.passUnretained(self).toOpaque())
    }
}
