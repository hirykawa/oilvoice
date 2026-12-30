import AVFoundation
import Combine
import UIKit

/// 待機（マイクを開いたまま待つ）と、その中で行う音声入力を受け持つ。キーボードからの操作もここで受ける。
@MainActor
final class DictationSession: ObservableObject {
    static let shared = DictationSession()

    @Published private(set) var state = LinkState()
    /// キーボードから開かれて話し始めたか（元のアプリへの戻り方を案内する）
    @Published var openedFromKeyboard = false
    /// モデルを初めて読み込んでいる（Neural Engine 向けの変換に 1 分ほどかかる）
    @Published private(set) var preparing = false

    private nonisolated(unsafe) let engine = SpeechEngine.shared
    private nonisolated(unsafe) let settings = AppSettings.shared
    private let models = ModelManager.shared
    private nonisolated let recorder = AudioRecorder()
    private var observer: LinkObserver?
    private var notes: [NSObjectProtocol] = []
    private var heartbeat: Timer?
    private var levelTimer: Timer?
    private var standbyUntil = Date.distantPast
    /// 今の音声入力を渡し終えたら、待機に戻らずに閉じる（電話などでマイクを取られたとき）
    private var closeAfterDelivery = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// モデルの読み込みと解放を、頼まれた順に行う
    private let modelQueue = DispatchQueue(label: "oilvoice.model", qos: .userInitiated)
    private var generation = 0
    /// 「入力」を押した時刻（待ち時間の記録用）
    private var finishedAt = Date()
    /// 認識（engine.queue の上だけで触る）
    private nonisolated(unsafe) var transcriber: LiveTranscriber?

    /// 話し終えたとき、途中の認識を打ち切る合図
    private var stopSignal = SpeechEngine.StopSignal()

    /// 認識に使う CPU のスレッド数。iOS はバックグラウンドで GPU を使えないので CPU で動かす
    private nonisolated static let threads: Int32 = 2
    /// 話している途中の認識は、かかった時間のこの倍だけ休んでから次に進む。
    /// iOS は、バックグラウンドで CPU を平均 80% 以上使い続けるアプリを止めるため（2 スレッド × 1/3 ≒ 67%）
    private nonisolated static let cpuRestRatio = 2.0
    /// 1 回の音声入力の上限
    private static let maxLength: TimeInterval = 5 * 60

    private init() {
        // 前回が途中で終わっていても、残った文字を片付けてから始める
        state.write()
        observer = LinkObserver([.start, .stop, .cancel, .consumed]) { signal in
            MainActor.assumeIsolated { DictationSession.shared.receive(signal) }
        }
        recorder.onLost = { MainActor.assumeIsolated { DictationSession.shared.end(error: "マイクが使えなくなりました") } }
        let nc = NotificationCenter.default
        notes = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
                let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated { DictationSession.shared.interrupted() }
            },
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DictationSession.shared.end(error: "マイクが使えなくなりました") }
            },
            nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DictationSession.shared.end() }
            },
        ]
    }

    private func receive(_ signal: Link.Signal) {
        DebugLog.log("signal: \(signal.rawValue), phase \(state.phase.rawValue)")
        switch signal {
        case .start: if state.phase == .ready { listen() }
        case .stop: finish()
        case .cancel: cancel()
        case .consumed: state.result = nil; publish()
        case .state: break
        }
    }

    // MARK: - モデル

    /// 選んだ方式のモデルを読み込む（読み込み済みなら何もしない）。modelQueue の上で呼ぶ
    private nonisolated func loadModel(_ kind: EngineKind) throws {
        let models = ModelManager.shared
        switch kind {
        case .coreML: try engine.load(recognizer: HaasRecognizer(directory: CoreMLModel.directory), vadPath: models.vadPath.path)
        case .cpu: try engine.load(asrPath: models.path(for: .q4_k).path, vadPath: models.vadPath.path, cpuThreads: Self.threads)
        }
    }

    /// アプリを開いたときに、先にモデルを読み込んでおく（話し始めてから待たないように）
    func warmUp() {
        let kind = settings.engine
        guard state.phase == .off, !preparing, models.isReady(kind) else { return }
        preparing = true
        modelQueue.async { [self] in
            let t0 = Date()
            var failure: String?
            do { try loadModel(kind) } catch { failure = String(describing: error) }
            DebugLog.log(String(format: "warm up %.2f s ", Date().timeIntervalSince(t0)) + (failure ?? "ok"))
            DispatchQueue.main.async { [self] in
                preparing = false
                if let failure { fail("認識モデルを読み込めません: \(failure)") }
                // 読み込んでいる間にアプリを離れていたら、メモリを空ける
                if state.phase == .off, UIApplication.shared.applicationState == .background { release() }
            }
        }
    }

    /// 使わないモデルを手放す（待機していないときだけ）
    func release() {
        guard state.phase == .off else { return }
        modelQueue.async { [self] in engine.unload() }
    }

    // MARK: - 待機

    /// 話し始める。待機していなければ、マイクを開いてから始める（アプリが前面にあるときだけ開ける）
    func start() async {
        guard state.phase == .off || state.phase == .ready else { return }
        if state.phase == .off {
            guard models.isReady(settings.engine) else {
                fail("先に認識モデルをダウンロードしてください"); return
            }
            guard AppInfo.feedPath != nil ? true : await AVAudioApplication.requestRecordPermission() else {
                fail("設定アプリで OilVoice のマイクを許可してください"); return
            }
            guard state.phase == .off else { return }   // 許可を待つ間に、もう一度押された
            do { try recorder.open() } catch {
                fail("マイクを開けません: \(error.localizedDescription)"); return
            }
            state.phase = .ready
            heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { DictationSession.shared.beat() }
            }
        }
        listen()
    }

    private func beat() {
        if state.phase == .ready, Date() > standbyUntil { end(); return }
        publish()
    }

    private func extendStandby() { standbyUntil = Date().addingTimeInterval(Double(settings.standbyMinutes) * 60) }

    /// 待機をやめてマイクを閉じる
    func end(error: String? = nil, keeping result: LinkState.Result? = nil) {
        generation += 1
        stopSignal.fire()
        heartbeat?.invalidate(); heartbeat = nil
        levelTimer?.invalidate(); levelTimer = nil
        recorder.close()
        recorder.discard()
        openedFromKeyboard = false
        engine.queue.async { [self] in transcriber = nil }
        // 使わない間はモデルを手放す。アプリを開いたままなら、またすぐ話せるように残す
        if UIApplication.shared.applicationState == .background { modelQueue.async { [self] in engine.unload() } }
        closeAfterDelivery = false
        state = LinkState(result: result, error: error)
        publish()
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    /// 電話などでマイクを取られた。話していた分は文字にしてから閉じる
    private func interrupted() {
        DebugLog.log("interrupted, phase \(state.phase.rawValue)")
        if state.phase == .ready { end() }
        guard state.phase == .listening || state.phase == .finishing else { return }
        closeAfterDelivery = true
        // マイクが止まるとすぐに休止されるので、認識し終えるまでの時間をもらう
        backgroundTask = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { DictationSession.shared.end() } }
        finish()
    }

    private func fail(_ message: String) {
        state.error = message
        publish()
    }

    private func publish() {
        state.updatedAt = Date()
        state.write()
    }

    // MARK: - 音声入力

    private func listen() {
        generation += 1
        let gen = generation
        let stop = SpeechEngine.StopSignal()
        stopSignal = stop
        state.phase = .listening
        state.fixed = ""; state.partial = ""; state.level = 0
        state.result = nil; state.error = nil
        recorder.beginCapture()
        publish()
        DebugLog.log("listen")

        let kind = settings.engine
        let keywords = settings.dictionary.keywordsString, alpha = settings.keywordsAlpha
        // モデルを読んでいる間も録音は進み、読み終えたら頭から認識する
        modelQueue.async { [self] in
            do {
                let t0 = Date()
                try loadModel(kind)
                DebugLog.log(String(format: "model ready in %.2f s", Date().timeIntervalSince(t0)))
            } catch {
                DebugLog.log("load failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    self.end(error: "認識モデルを読み込めません: \(error.localizedDescription)")
                }
                return
            }
            engine.queue.async { [self] in
                transcriber = LiveTranscriber(engine: engine, recorder: recorder, settings: settings,
                                              keywords: keywords, alpha: alpha, guardKeywords: true,
                                              tuning: kind == .coreML ? .neuralEngine : .cpu, stop: stop)
                step(gen, restRatio: kind == .coreML ? 0.5 : Self.cpuRestRatio)
            }
        }
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in
            MainActor.assumeIsolated {
                let me = DictationSession.shared
                guard me.state.phase == .listening else { return }
                me.state.level = me.state.level * 0.5 + me.recorder.level * 0.5
                me.publish()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxLength) { [weak self] in
            guard let self, gen == self.generation else { return }
            self.finish()
        }
    }

    /// 話している途中の認識を 1 回進め、少し休んでから次を予約する（engine.queue の上で呼ぶ）
    private nonisolated func step(_ gen: Int, restRatio: Double) {
        guard let t = transcriber else { return }
        let t0 = ProcessInfo.processInfo.systemUptime
        let u = t.step()
        let spent = ProcessInfo.processInfo.systemUptime - t0
        DispatchQueue.main.async { [self] in
            guard gen == generation, state.phase == .listening else { return }
            if state.fixed != u.fixed || state.partial != u.tail {
                state.fixed = u.fixed
                state.partial = u.tail
                publish()
            }
            engine.queue.asyncAfter(deadline: .now() + max(0.12, spent * restRatio)) { [self] in step(gen, restRatio: restRatio) }
        }
    }

    /// 話し終えた。残りを認識して、文字をキーボードに渡す
    func finish() {
        guard state.phase == .listening else { return }
        let gen = generation
        DebugLog.log("finish")
        stopSignal.fire()
        finishedAt = Date()
        levelTimer?.invalidate(); levelTimer = nil
        state.phase = .finishing
        state.level = 0
        openedFromKeyboard = false
        publish()
        // 話し終わりの取りこぼしを防ぐため、ほんの少し待ってから止める
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            recorder.endCapture()
            // モデルを読んでいる途中なら、読み終わるのを待ってから認識する
            DispatchQueue.global(qos: .userInitiated).async { [self] in waitAndFinish(gen, tries: 100) }
        }
    }

    private nonisolated func waitAndFinish(_ gen: Int, tries: Int) {
        engine.queue.async { [self] in
            if transcriber == nil, tries > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { self.waitAndFinish(gen, tries: tries - 1) }
                return
            }
            let t0 = Date()
            let raw = transcriber?.finish() ?? ""
            let failure = transcriber?.failure.map { String(describing: $0) }
            transcriber = nil
            DebugLog.log(String(format: "final recognition %.2f s", Date().timeIntervalSince(t0)))
            DispatchQueue.main.async { self.deliver(raw, gen, failure: failure) }
        }
    }

    private func deliver(_ raw: String, _ gen: Int, failure: String?) {
        guard gen == generation, state.phase == .finishing else { return }
        SpeedRecord(engine: settings.engine.rawValue, audio: Double(recorder.count) / Double(SpeechEngine.sampleRate),
                    wait: Date().timeIntervalSince(finishedAt),
                    background: UIApplication.shared.applicationState == .background, error: failure).save()
        recorder.discard()
        let text = TextFormatter.finalize(raw, settings: settings)
        DebugLog.log("result: " + DebugLog.userText(text))
        state.phase = .ready
        state.fixed = ""; state.partial = ""
        state.result = text.isEmpty ? nil : .init(id: UUID(), text: text)
        if text.isEmpty {
            state.error = failure == nil ? "声を聞き取れませんでした"
                : settings.engine == .coreML ? "認識に失敗しました。設定 › 認識の方式 で CPU に切り替えると使えることがあります" : "認識に失敗しました"
        }
        if closeAfterDelivery { end(error: state.error, keeping: state.result); return }
        extendStandby()
        publish()
    }

    func cancel() {
        guard state.phase == .listening || state.phase == .finishing else { return }
        DebugLog.log("cancel")
        generation += 1
        stopSignal.fire()
        levelTimer?.invalidate(); levelTimer = nil
        recorder.endCapture()
        recorder.discard()
        openedFromKeyboard = false
        engine.queue.async { [self] in transcriber = nil }
        if closeAfterDelivery { end(); return }
        state.phase = .ready
        state.fixed = ""; state.partial = ""; state.level = 0
        extendStandby()
        publish()
    }
}
