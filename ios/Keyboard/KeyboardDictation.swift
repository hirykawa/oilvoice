@preconcurrency import AVFoundation
import UIKit
import HaasCoreML

/// キーボードでの音声入力 1 回分。重い処理は同時に 1 つだけ動かす。
@MainActor
final class KeyboardDictation {
    var updated: ((DictationState) -> Void)?
    var completed: ((String?, String?) -> Void)?
    static let limitSeconds = 300
    private let microphone = WebMicrophone()
    private let settings = KeyboardPreferences.read()
    private var voiceprint: [Float]?
    // 認識中に届いた音声はまとめて渡す。通知だけを間引き、音声は捨てない。
    private let updates = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var worker: Task<Void, Never>?
    private static var previous: Task<Void, Never>?
    private static var cache: (model: KeyboardRecognizer, expires: TimeInterval)?
    private static var expiry: Task<Void, Never>?
    private static var cacheGeneration = 0
    private static var version: String?
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func releaseModel() {
        cacheGeneration += 1
        expiry?.cancel()
        expiry = nil
        cache = nil
    }

    private static func reuseBriefly(_ model: KeyboardRecognizer) {
        cache = (model, now + 30)
        expiry = Task {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            releaseModel()
        }
    }

    private let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    private var converter: AVAudioConverter?
    private var deadline: Task<Void, Never>?
    private var samples = [Float]()
    private var committedCount = 0
    private var fixed = ""
    private var openText = ""
    private var level: Float = 0
    private var requestedAt: TimeInterval = 0
    private var startedAt: TimeInterval?
    private var finishedAt: TimeInterval?
    private var speed = KeyboardSpeed()
    private var ended = false

    func start(in view: UIView) {
        guard let url = Link.keyboardModel, FileManager.default.fileExists(atPath: url.appendingPathComponent("encoder.mlmodelc").path) else {
            end(error: "OilVoice のホームで日本語音声認識モデルを取得してください。"); return
        }
        do {
            if let voice = try FocusVoice.read(), voice.enabled { voiceprint = voice.embedding }
        } catch {
            end(error: "登録した声を読み込めません。本体の設定でフォーカスモードを確認してください。")
            return
        }
        // 「話す」を押した時点でマイクとモデルを並行して準備する。
        // 直前にキャンセルした推論が残っていれば、同じモデルを同時利用しないよう待つ。
        requestedAt = Self.now
        let previous = Self.previous
        worker = Task { [weak self] in
            await previous?.value
            guard let self, !ended else { return }
            await recognize(url)
        }
        Self.previous = worker
        microphone.failed = { [weak self] reason in self?.end(error: reason) }
        microphone.audio = { [weak self] pcm, level in self?.append(pcm, level) }
        microphone.start(in: view)
    }

    private func append(_ pcm: AVAudioPCMBuffer, _ level: Float) {
        guard !ended, finishedAt == nil else { return }
        self.level = level
        if startedAt == nil {
            startedAt = Self.now
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.limitSeconds)) } catch { return }
                self?.finish()
            }
        }
        if converter?.inputFormat != pcm.format { converter = AVAudioConverter(from: pcm.format, to: format) }
        let frames = AVAudioFrameCount(ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate)) + 32
        guard let converter, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            end(error: "音声の変換に失敗しました"); return
        }
        var supplied = false
        let status = converter.convert(to: buffer, error: nil) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return pcm
        }
        guard status != .error, let channel = buffer.floatChannelData?[0] else {
            end(error: "音声の変換に失敗しました"); return
        }
        let count = Int(buffer.frameLength)
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        speed.audio += Double(count) / format.sampleRate
        updates.continuation.yield()
        publish()
    }

    private func publish() {
        updated?(DictationState(phase: finishedAt == nil ? .listening : .finishing,
                           fixed: fixed, partial: openText, level: level,
                           seconds: Int(Self.now - (startedAt ?? Self.now))))
    }

    func finish() {
        guard !ended, startedAt != nil, finishedAt == nil else { return }
        finishedAt = Self.now
        publish()
        microphone.stop()
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            self?.end(error: "音声認識がタイムアウトしました")
        }
        updates.continuation.yield()
    }

    private func recognize(_ url: URL) async {
        let current = Link.defaults?.string(forKey: Link.modelVersionKey)
        if Self.version != current {
            Self.releaseModel()
            Self.version = current
        }
        let generation = Self.cacheGeneration
        if let cached = Self.cache, cached.expires <= Self.now { Self.cache = nil }
        let cached = Self.cache
        Self.cache = nil
        Self.expiry?.cancel()
        do {
            let model: KeyboardRecognizer
            if let cached {
                speed.reused = true
                model = cached.model
            } else {
                model = try await KeyboardRecognizer.load(url)
            }
            speed.streaming = model.method == .stream
            speed.load = Self.now - requestedAt
            defer {
                // 再利用するのはモデルだけ。辞書、録音、認識途中の文字は毎回作り直す。
                if generation == Self.cacheGeneration { Self.reuseBriefly(model) }
            }
            guard !ended else { return }
            let live = try model.session(settings, voiceprint: voiceprint)
            speed.focused = voiceprint != nil
            for await _ in updates.stream {
                guard !ended else { return }
                try live.push(samples)
                samples.removeAll(keepingCapacity: true)
                if finishedAt != nil {
                    // 確定済みの文はそのまま残し、まだ処理していない末尾だけを確定する。
                    _ = try await live.flush()
                    guard !ended else { return }
                    appendCommitted(live)
                    let text = TextFormatter.finalize(fixed, settings: settings)
                    if text.isEmpty { end(error: "声を聞き取れませんでした") }
                    else { end(text: text) }
                    return
                }
                // 1 回ずつ最新の音声と終了要求を確認し、古い途中表示を順番待ちさせない。
                if try await live.step() {
                    guard !ended else { return }
                    appendCommitted(live)
                    // stream では draft は常に空。確定したフレーズを二重に表示しない。
                    openText = TextFormatter.clean(live.openText, settings: settings)
                    if speed.firstText == nil, finishedAt == nil, let startedAt, !fixed.isEmpty || !openText.isEmpty {
                        speed.firstText = Self.now - startedAt
                    }
                    publish()
                    updates.continuation.yield()
                }
            }
        } catch {
            if !ended {
                Self.releaseModel()
                end(error: "音声認識に失敗しました。繰り返す場合は OilVoice の「設定」→「モデル管理」で再取得してください。")
            }
        }
    }

    private func appendCommitted(_ live: LiveSession) {
        for phrase in live.phrases.dropFirst(committedCount) {
            fixed = TextFormatter.concat([fixed, TextFormatter.clean(phrase.text, settings: settings)])
        }
        committedCount = live.phrases.count
    }

    func cancel() { end() }

    private func end(text: String? = nil, error: String? = nil) {
        guard !ended else { return }
        ended = true
        microphone.stop()
        deadline?.cancel()
        updates.continuation.finish()
        worker?.cancel()
        if let finishedAt, text != nil || error != nil {
            speed.wait = Self.now - finishedAt
            speed.error = error
            speed.save()
        }
        completed?(text, error)
    }
}

/// 端末が音声の速度に追いつく場合は stream_fast で 160 ms ずつ認識する。
/// 読み込み、速度の判定、録音本番は同じモデルを直列で使う。
private struct KeyboardRecognizer {
    let asr: HaasTranscriber
    let method: LiveMethod
    // stream_fast に必要な最小の右文脈。既定の 8 フレームから 4 に短縮する。
    private static let right = 4

    static func load(_ url: URL) async throws -> Self {
        let model = try await HaasTranscriber.load(directory: url, computeUnits: .cpuAndNeuralEngine)
        try Task.checkCancellation()
        // モデルを解放した後も、遅かった時刻だけを保存して二重の準備を避ける。
        let key = "haasStreamSlowAt"
        let last = UserDefaults.standard.object(forKey: key) as? Date
        let recentlySlow = last.map { (0..<600).contains(-$0.timeIntervalSinceNow) } ?? false
        if !recentlySlow {
            do {
                try await model.prepare(streaming: true, right: right)
                if try await keepsUp(model) {
                    return Self(asr: model, method: .stream)
                }
                UserDefaults.standard.set(Date(), forKey: key)
            } catch {
                // ストリーミングの初期化ができない場合も区間認識を使える。
                try Task.checkCancellation()
            }
            model.releaseEncoder(windows: false, streaming: true)
        }
        try Task.checkCancellation()
        try await model.prepare(windows: [512])
        return Self(asr: model, method: .draft)
    }

    private static func keepsUp(_ model: HaasTranscriber) async throws -> Bool {
        // 実音声はまだ渡さない。初期化済みの状態で 2 回とも処理が遅い場合だけ切り替える。
        let probe = try model.makeStreamSession(right: right)
        let frames = probe.rightFrames + 2 * probe.chunkFrames
        try probe.push([Float](repeating: 0, count: frames * probe.samplesPerFrame + 1))
        let budget = Double(probe.chunkFrames * probe.samplesPerFrame) / Double(probe.sampleRate)
        for _ in 0..<2 {
            try Task.checkCancellation()
            let start = ContinuousClock.now
            guard try await probe.step() else { return false }
            if start.duration(to: .now) <= .seconds(budget) { return true }
        }
        return false
    }

    func session(_ settings: KeyboardPreferences, voiceprint: [Float]?) throws -> LiveSession {
        // ストリーミングでは処理済みの位置に戻らず、息継ぎか 15 秒で区切る。
        let phrases = PhraseConfig(pauseSeconds: 0.4, maxSeconds: method == .stream ? 15 : 4.8,
                                   cutSearchSeconds: method == .stream ? 0 : 1,
                                   minAudioSeconds: 0.3, minSpeechSeconds: 0.1)
        return try LiveSession(transcriber: asr, method: method, right: method == .stream ? Self.right : nil,
                               mode: settings.transcriptMode.rawValue,
                               speakerEmbedding: voiceprint,
                               vocabulary: settings.vocabulary,
                               phrases: phrases, readInterval: method == .stream ? nil : 0.4)
    }
}
