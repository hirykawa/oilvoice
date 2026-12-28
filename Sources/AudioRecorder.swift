import AVFoundation
import Foundation

/// マイクの音を 16 kHz モノラル float に変換して溜める。マイクは録音している間だけ開く。
/// マイクの開け閉めは `micQueue` で行う。macOS はマイクの問い合わせから戻らないことがあり（Bluetooth ヘッドセットの
/// 状態によって `AVAudioEngine.inputNode` が止まったままになる）、メインスレッドでするとアプリごと固まるため。
final class AudioRecorder: @unchecked Sendable {
    /// engine・converter・configObserver・engineRunning は、このキューの上だけで触る
    private let micQueue = DispatchQueue(label: "oilvoice.mic", qos: .userInitiated)
    /// マイクを開けなかったとき（メインスレッドで呼ぶ）
    var onStartFailed: ((Error) -> Void)?
    /// マイクを開くたびに作り直す。使い回すと、マイクが切り替わったあとに前のマイクの形式のまま
    /// installTap して例外で落ちる（48 kHz の外付けマイク → 16 kHz の USB スピーカーフォンなど）。
    private var engine = AVAudioEngine()
    private var configObserver: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var samples: [Float] = []
    /// 録音中（samples に溜めている）か
    private(set) var isRunning = false
    /// マイク（AVAudioEngine）が動いているか
    private var engineRunning = false
    /// いまの engine を開いたときのマイクのサンプルレート
    private var tapSampleRate: Double = 0
    /// 直近の音量（0〜1）。ゲージ表示用。
    private(set) var level: Float = 0
    private var convertFailures = 0
    /// 区間内の最大 RMS（ログ用、読むと 0 に戻る）
    var peak: Float = 0
    func takePeak() -> Float { let p = peak; peak = 0; return p }

    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.sampleRate),
                                       channels: 1, interleaved: false)!

    /// マイクの代わりに流す音声ファイル（テスト・評価用）。OILVOICE_FEED で指定するか、評価が設定する
    var feedURL: URL? = AppInfo.feedPath.map { URL(fileURLWithPath: $0) }
    /// 流す速さ（1 = 実時間）
    var feedSpeed: Double = AppInfo.feedSpeed ?? 1
    /// ファイルを流し終えたとき（メインスレッドで呼ぶ）
    var onFeedEnd: (() -> Void)?
    /// 録音を始めてから最初の音が届いたとき（メインスレッドで呼ぶ）。Bluetooth などはマイクが開くまで時間がかかる
    var onFirstBuffer: (() -> Void)?
    private var startedAt: TimeInterval = 0
    private var gotFirstBuffer = false

    private var isFeed: Bool { feedURL != nil }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - マイク

    private func startEngine() throws {
        guard !engineRunning else { return }
        try openEngine()
    }

    /// 新しい engine を作ってマイクを開き、いまの engine と入れ替える。
    /// 前の engine は、新しいほうが動き出してから閉じる（開き直しのとき。下の restartEngine を参照）。
    private func openEngine() throws {
        let old = engineRunning ? engine : nil
        let oldObserver = configObserver
        let next = AVAudioEngine()
        let input = next.inputNode
        let voiceProcessing = AppSettings.shared.voiceProcessing
        if voiceProcessing {
            // Apple の音声処理（雑音・エコー除去）。形式が変わるので、形式を読む前に入れる
            do {
                try input.setVoiceProcessingEnabled(true)
                // 既定では再生中のほかの音を大きく下げるので、下げ幅を最小にする
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                DebugLog.log("recorder: voice processing unavailable: \(error.localizedDescription)")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AppError("マイクが見つかりません")
        }
        let conv = AVAudioConverter(from: format, to: target)
        // 音声処理を入れると多チャンネルになることがあるので、先頭のチャンネルだけでなく混ぜて 1 チャンネルにする
        if voiceProcessing { conv?.downmix = true }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak next] buffer, _ in
            // 入れ替えたあとに前の engine から届いた音は捨てる
            guard let self, let next, self.engine === next else { return }
            self.handle(buffer)
        }
        next.prepare()
        try next.start()
        // ここから新しい engine の音を受ける
        converter = conv
        engine = next
        tapSampleRate = format.sampleRate
        engineRunning = true
        if let o = oldObserver { NotificationCenter.default.removeObserver(o) }
        if let old {
            old.inputNode.removeTap(onBus: 0)
            old.stop()
        }
        // 録音中にマイクが切り替わると engine が止まるので、新しいマイクで開き直す
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: next, queue: nil
        ) { [weak self, weak next] _ in self?.micQueue.async { if let next { self?.restartEngine(next) } } }
        DebugLog.log("recorder: engine started, input \(format.sampleRate) Hz \(format.channelCount) ch, voice processing \(voiceProcessing), device \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "?")")
    }

    /// マイクの構成が変わった知らせを受けたとき。
    /// Bluetooth ヘッドセットは、マイクを開くと通話モード（16 kHz など）に切り替わり、そのとき知らせが来る。
    /// ここでマイクを閉じてから開き直すと、閉じた瞬間にヘッドセットが元のモードへ戻り、開くとまた切り替わって
    /// 知らせが来る…を繰り返して、いつまでも音が届かない。そこで、
    /// - engine が動いたままで形式も変わっていなければ、何もしない
    /// - 開き直すときは、前の engine を閉じる前に新しい engine を開く（マイクを手放さない）
    private func restartEngine(_ source: AVAudioEngine) {
        guard engineRunning, isRunning, source === engine else { return }
        let hw = engine.inputNode.inputFormat(forBus: 0).sampleRate
        if engine.isRunning, hw == tapSampleRate {
            DebugLog.log("recorder: configuration change ignored (still running, \(hw) Hz)")
            return
        }
        DebugLog.log("recorder: input device changed (\(tapSampleRate) → \(hw) Hz, running \(engine.isRunning)), reopening")
        do {
            try openEngine()
        } catch {
            DebugLog.log("recorder: reopen failed: \(error.localizedDescription)")
            stopEngine()
        }
    }

    private func stopEngine() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
        guard engineRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engineRunning = false
        DebugLog.log("recorder: engine stopped")
    }

    func start() throws {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(SpeechEngine.sampleRate * 60)
        lock.unlock()
        level = 0
        startedAt = ProcessInfo.processInfo.systemUptime
        gotFirstBuffer = false
        // テスト用：feedURL があれば、マイクの代わりにそのファイルを流す
        if let feed = feedURL {
            // 実際のマイクで覚えた声の大きさに左右されないように、毎回同じ状態から始める
            Self.envelope = Self.initialEnvelope
            gain = Self.targetGain
            isRunning = true
            startFeed(feed)
            return
        }
        // 前回までに覚えた声の大きさから、最初から適切な増幅率で始める
        gain = Self.targetGain
        isRunning = true
        DebugLog.log("recorder: recording, gain \(Int(gain))")
        micQueue.async { [weak self] in
            guard let self, self.isRunning else { return }   // 開く前に止められた
            do {
                try self.startEngine()
            } catch {
                self.isRunning = false
                DebugLog.log("recorder: start failed: \(error.localizedDescription)")
                DispatchQueue.main.async { self.onStartFailed?(error) }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        feedStop = true
        if isFeed { return }
        UserDefaults.standard.set(Self.envelope, forKey: "micEnvelope")
        micQueue.async { [weak self] in
            // 閉じる前にまた録音が始まっていたら、開いたままにする
            guard let self, !self.isRunning else { return }
            self.stopEngine()
        }
    }

    private var feedStop = false
    private func startFeed(_ url: URL) {
        feedStop = false
        Task.detached { [weak self] in
            guard let all = try? await FileTranscriber.decode(url) else {
                DebugLog.log("feed: decode failed")
                DispatchQueue.main.async { [weak self] in self?.onFeedEnd?() }
                return
            }
            DebugLog.log("feed: \(all.count) samples")
            let pause = UInt64(100_000_000 / max(0.1, self?.feedSpeed ?? 1))
            var i = 0
            while i < all.count, let self, !self.feedStop {
                let j = min(all.count, i + 1600)
                var part = Array(all[i..<j])
                part.withUnsafeMutableBufferPointer { self.ingest($0) }
                i = j
                try? await Task.sleep(nanoseconds: pause)
            }
            if let self, !self.feedStop { DispatchQueue.main.async { [weak self] in self?.onFeedEnd?() } }
        }
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if err != nil || out.frameLength == 0 {
            convertFailures += 1
            if convertFailures % 50 == 1 { DebugLog.log("recorder: convert produced no frames (\(err?.localizedDescription ?? "0 frames"), in \(buffer.frameLength))") }
        }
        guard err == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        if !gotFirstBuffer {
            gotFirstBuffer = true
            let ms = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
            DebugLog.log("recorder: first audio \(ms) ms after start")
            DispatchQueue.main.async { [weak self] in self?.onFirstBuffer?() }
        }
        ingest(UnsafeMutableBufferPointer(start: ch, count: Int(out.frameLength)))
    }

    /// 届いた音を増幅し、音量を測って溜める（マイクとファイルで共通）
    private func ingest(_ p: UnsafeMutableBufferPointer<Float>) {
        guard p.count > 0 else { return }
        applyGain(p)
        var sum: Float = 0
        for v in p { sum += v * v }
        let rms = (sum / Float(p.count)).squareRoot()
        level = min(1, rms * 8)
        peak = max(peak, rms)
        lock.lock()
        if isRunning { samples.append(contentsOf: p) }
        lock.unlock()
    }

    // MARK: - 自動ゲイン
    // Bluetooth ヘッドセットなどは音がとても小さく（-60 dB 前後）、そのままだと VAD が反応しない。
    // 直近の最大振幅を追い、話し声のピークが 0.3 前後になるように増幅する。

    /// 直近の最大振幅（ゆっくり下がる）。次の録音・次の起動にも引き継ぐ。
    private static let initialEnvelope: Float = 0.01
    private static var envelope: Float = {
        let v = UserDefaults.standard.float(forKey: "micEnvelope")
        return v > 0 ? min(v, 0.1) : initialEnvelope
    }()
    private static var targetGain: Float { min(80, max(1, 0.3 / envelope)) }
    private(set) var gain: Float = 1

    private func applyGain(_ p: UnsafeMutableBufferPointer<Float>) {
        var m: Float = 0
        for v in p { m = max(m, abs(v)) }
        // 上がるときは即座に、下がるときはゆっくり（1 バッファ 64 ms で 6% ずつ）
        Self.envelope = max(m, Self.envelope * 0.94, 0.0005)
        let target = Self.targetGain
        // 下げるときは速く（音割れ防止）、上げるときはなめらかに
        gain += (target - gain) * (target < gain ? 0.5 : 0.2)
        let g = gain
        for i in p.indices { p[i] = Self.softLimit(p[i] * g) }
    }

    /// 0.6 までは素通しし、その先は tanh でなめらかに ±1 に収める。
    /// 増幅しすぎた声を ±1 で切り捨てると波形の頭が潰れて子音が濁り、認識が崩れるため。
    static func softLimit(_ x: Float) -> Float {
        let t: Float = 0.6
        let a = abs(x)
        guard a > t else { return x }
        let y = t + (1 - t) * tanh((a - t) / (1 - t))
        return x < 0 ? -y : y
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return samples.count }

    /// [from, to) のコピーを取り出す
    func slice(_ from: Int, _ to: Int? = nil) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let end = min(to ?? samples.count, samples.count)
        let start = max(0, min(from, end))
        return Array(samples[start..<end])
    }
}
