import AppKit
import Foundation

/// 1回の音声入力（起動 → 話す → 確定して入力）を受け持つ。
final class DictationController: ObservableObject {
    enum Phase: Equatable { case idle, listening, finishing(String), error(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var committedText = ""
    @Published private(set) var partialText = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var willSend = false
    /// 入力先から別のアプリに移っているとき、入力先のアプリ名（パネルに「→ Slack に入力します」と出す）
    @Published private(set) var elsewhereTarget: String?

    private let engine = SpeechEngine.shared
    private let settings = AppSettings.shared
    private let recorder = AudioRecorder()
    private var timer: Timer?
    private var busy = false
    private var finishing = false
    private var generation = 0

    /// 認識（engine.queue の上だけで触る）
    private var transcriber: LiveTranscriber?
    /// 辞書の語（画面の語を足す前）
    private var keywords = ""
    /// 入力を始めたときの入力先（AI 整形に参考として渡す）
    private var context: InputContext?
    /// 入力を始めたときの入力欄。話している間に別の画面に移っても、ここに入れる
    private(set) var target: InsertTarget?
    private var activationObserver: NSObjectProtocol?

    /// 評価用：確定した文字（整形・入力の前）を受け取る。これがあると AI 整形も入力もしない
    var onResult: ((String) -> Void)?

    var onShow: (() -> Void)?
    var onHide: (() -> Void)?
    var onActiveChanged: ((Bool) -> Void)?

    var isActive: Bool { phase != .idle }
    var isFinishing: Bool { if case .finishing = phase { return true }; return false }

    // MARK: - 開始

    func start() {
        if case .error = phase { reset() }   // 入力できなかった知らせが出ていても、すぐ次を始められる
        guard phase == .idle else { return }
        guard engine.isLoaded else {
            phase = .error("モデルを準備中です。メニューバーの OilVoice から状態を確認してください。")
            onShow?()
            onActiveChanged?(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.reset() }
            return
        }
        generation += 1
        committedText = ""
        partialText = ""
        willSend = false
        finishing = false
        // 評価で比べるために、環境変数で上書きできる（OILVOICE_ALPHA=3、OILVOICE_GUARD=0、OILVOICE_NO_DICT=1）
        let env = ProcessInfo.processInfo.environment
        keywords = env["OILVOICE_NO_DICT"] != nil ? "" : settings.keywordsString
        let alpha = env["OILVOICE_ALPHA"].flatMap(Double.init) ?? settings.keywordsAlpha
        let guardKeywords = env["OILVOICE_GUARD"] != "0"
        // パネルを出す前（フォーカスがまだ入力欄にあるうち）に読む
        context = AIFormatter.isAvailable(settings) && onResult == nil
            ? InputContext.capture(includeText: settings.aiSendSurroundingText) : nil
        target = AppInfo.isTestMode || onResult != nil ? nil : InsertTarget.capture()
        elsewhereTarget = nil
        DebugLog.log("target: \(target?.appName ?? "none"), element \(target?.element != nil), window \(target?.windowTitle != nil)")
        if let target {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self.elsewhereTarget = app?.processIdentifier == target.pid ? nil : (target.appName ?? "元のアプリ")
            }
        }
        recorder.onFirstBuffer = { [weak self, gen = generation] in
            // 起動音はマイクが実際に開いてから鳴らす（Bluetooth などは開くまでに時間がかかり、その間の声が落ちるため）
            guard let self, gen == self.generation, self.phase == .listening else { return }
            if self.settings.playSounds { NSSound(named: "Tink")?.play() }
        }
        do {
            try recorder.start()
        } catch {
            phase = .error("録音を始められません: \(error.localizedDescription)")
            onShow?()
            onActiveChanged?(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.reset() }
            return
        }
        DebugLog.log("start")
        if settings.useScreenContext, !AppInfo.isTestMode {
            collectScreenTerms()
        }
        engine.queue.async { [self, keywords] in
            transcriber = LiveTranscriber(engine: engine, recorder: recorder, settings: settings,
                                          keywords: keywords, alpha: alpha, guardKeywords: guardKeywords)
        }
        phase = .listening
        onShow?()
        onActiveChanged?(true)
        if let sec = ProcessInfo.processInfo.environment["OILVOICE_AUTOCONFIRM"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + sec) { [weak self] in self?.confirm(reason: "test") }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    /// 画面に見えているウインドウ（入力中のアプリと、各ディスプレイの一番上）の語を拾い、届いたら以降の認識の語彙に足す（録音はその間も進める）
    private func collectScreenTerms() {
        let gen = generation
        let base = keywords
        let dictionary = settings.dictionary
        ScreenContext.collect(limit: settings.screenContextLimit) { [weak self] terms in
            guard let self, !terms.isEmpty else { return }
            let merged = ScreenContext.mergeKeywords(base, terms: terms, dictionary: dictionary)
            // 届くまでに次の入力が始まっていたら使わない（generation はメインで変わるので、メインで確かめる）
            DispatchQueue.main.async {
                guard gen == self.generation, self.phase != .idle else { return }
                self.engine.queue.async { self.transcriber?.keywords = merged }
            }
            DebugLog.log("screen terms: " + (AppInfo.isDev ? terms.joined(separator: " / ") : "\(terms.count)"))
        }
    }

    private func tick() {
        level = level * 0.6 + recorder.level * 0.4
        guard phase == .listening, !busy else { return }
        busy = true
        let gen = generation
        engine.queue.async { [weak self] in
            guard let self else { return }
            guard let u = self.transcriber?.step() else {
                DispatchQueue.main.async { self.busy = false }
                return
            }
            let (committed, partial, autoSend) = (u.fixed, u.tail, u.autoSend)
            DispatchQueue.main.async {
                self.busy = false
                guard gen == self.generation, self.phase == .listening else { return }
                self.committedText = committed
                self.partialText = partial
                let (_, send) = TextFormatter.extractSendCommand(TextFormatter.concat([committed, partial]), settings: self.settings)
                self.willSend = send
                if autoSend { self.confirm(reason: "autoSend") }  // 「送信して」で話し終えたら、そのまま送信
            }
        }
    }

    /// 評価用：マイクの代わりに音声ファイルを流し、流し終えたら確定する
    func startFeeding(_ url: URL, speed: Double) {
        recorder.feedURL = url
        recorder.feedSpeed = speed
        recorder.onFeedEnd = { [weak self] in self?.confirm(reason: "feedEnd") }
        start()
    }

    // MARK: - 確定・取り消し

    func confirm(reason: String = "key") {
        guard phase == .listening, !finishing else { return }
        DebugLog.log("confirm (\(reason))")
        finishing = true
        timer?.invalidate(); timer = nil
        phase = .finishing("文字にしています…")
        let gen = generation
        // 話し終わりの取りこぼしを防ぐため、ほんの少し待ってから止める
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            recorder.stop()
            engine.queue.async { [self] in
                let text = transcriber?.finish() ?? ""
                transcriber = nil
                DispatchQueue.main.async { self.deliver(text, gen: gen) }
            }
        }
    }

    private func deliver(_ raw: String, gen: Int) {
        guard gen == generation else { return }
        if let onResult {
            reset()
            onResult(raw)
            return
        }
        let (extracted, send) = TextFormatter.extractSendCommand(raw, settings: settings)
        var text = extracted
        committedText = text
        partialText = ""
        willSend = send
        guard !text.isEmpty || send else { reset(); return }

        if AIFormatter.isAvailable(settings), !text.isEmpty {
            phase = .finishing("AI で整形しています…")
            Task { [weak self] in
                guard let self else { return }
                let source = text
                let context = self.context
                var formatted = source
                do { formatted = try await AIFormatter.formatWithTimeout(source, settings: self.settings, context: context) } catch {
                    NSLog("OilVoice AI format failed: \(error.localizedDescription)")
                }
                let out = formatted
                await MainActor.run {
                    guard gen == self.generation else { return }
                    self.insert(TextFormatter.finalize(out, settings: self.settings), send: send)
                }
            }
        } else {
            text = TextFormatter.finalize(text, settings: settings)
            insert(text, send: send)
        }
    }

    private func insert(_ text: String, send: Bool) {
        DebugLog.log("insert send=\(send): " + DebugLog.userText(text))
        let target = self.target
        reset()
        // テストモードでは入力欄に貼り付けない
        if AppInfo.isTestMode { return }
        // オーバーレイが消えてから入力する
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            TextInserter.deliver(text, to: target, method: self.settings.insertMethod, send: send) { [weak self] landed in
                guard let self, !landed, !text.isEmpty else { return }
                self.notify("元の入力欄に入れられなかったので、クリップボードにコピーしました（⌘V で貼り付け）")
            }
            History.shared.add(text)
        }
        if settings.playSounds { NSSound(named: send ? "Pop" : "Morse")?.play() }
    }

    /// 入力が終わった後の知らせを、パネルに少しだけ出す
    private func notify(_ message: String) {
        guard phase == .idle else { return }
        phase = .error(message)
        onShow?()
        if settings.playSounds { NSSound(named: "Basso")?.play() }
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, gen == self.generation, case .error = self.phase else { return }
            self.reset()
        }
    }

    func cancel() {
        guard phase != .idle else { return }
        DebugLog.log("cancel")
        recorder.stop()
        engine.queue.async { [self] in transcriber = nil }
        reset()
    }

    private func reset() {
        generation += 1
        timer?.invalidate(); timer = nil
        recorder.stop()
        busy = false
        finishing = false
        phase = .idle
        level = 0
        target = nil
        elsewhereTarget = nil
        if let o = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); activationObserver = nil }
        onHide?()
        onActiveChanged?(false)
    }
}

/// 最近の入力（メニューから再コピーできるように）
final class History: ObservableObject {
    static let shared = History()
    @Published private(set) var items: [String] = []
    func add(_ s: String) {
        guard !s.isEmpty else { return }
        items.insert(s, at: 0)
        if items.count > 10 { items.removeLast() }
    }
}
