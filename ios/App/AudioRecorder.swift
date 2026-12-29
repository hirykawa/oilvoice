import AVFoundation
import Foundation

/// マイクの音を 16 kHz モノラル float に変換して溜める（iOS 版）。
///
/// iOS では、バックグラウンドのアプリが新しくマイクを開くことはできない。そこで待機している間もマイクを開いたままにし、
/// キーボードから「話す」を押されたときだけ音を溜める。溜めていない間の音は、その場で捨てる。
final class AudioRecorder: @unchecked Sendable {
    /// マイクが止まり、開き直せなかったとき（メインスレッドで呼ぶ）
    var onLost: (() -> Void)?

    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var observers: [NSObjectProtocol] = []
    private(set) var isOpen = false

    private let lock = NSLock()
    /// ここから下は lock を取って触る
    private var samples: [Float] = []
    private var capturing = false
    private var levelValue: Float = 0
    private var peakValue: Float = 0
    private var autoGain = AutoGain()

    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechEngine.sampleRate),
                                       channels: 1, interleaved: false)!

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    var level: Float { locked { levelValue } }
    var gain: Float { locked { autoGain.gain } }
    func takePeak() -> Float { locked { let p = peakValue; peakValue = 0; return p } }
    var count: Int { locked { samples.count } }

    /// [from, to) のコピーを取り出す
    func slice(_ from: Int, _ to: Int? = nil) -> [Float] {
        locked {
            let end = min(to ?? samples.count, samples.count)
            let start = max(0, min(from, end))
            return Array(samples[start..<end])
        }
    }

    // MARK: - マイクの開け閉め（メインスレッドで呼ぶ）

    func open() throws {
        guard !isOpen else { return }
        let session = AVAudioSession.sharedInstance()
        // ほかのアプリの音楽などを止めない
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        try session.setActive(true)
        do { try startEngine() } catch {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
        isOpen = true
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        endCapture()
        stopEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        DebugLog.log("recorder: closed")
    }

    private func startEngine() throws {
        engine = AVAudioEngine()
        #if DEBUG
        if let path = AppInfo.feedPath { try startFeed(path); return }
        #endif
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AppError("マイクが見つかりません") }
        converter = AVAudioConverter(from: format, to: target)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.handle(buffer) }
        engine.prepare()
        try engine.start()
        // イヤホンの抜き差しなどで engine が止まるので、新しいマイクで開き直す
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in self?.restart() })
        DebugLog.log("recorder: opened, input \(format.sampleRate) Hz \(format.channelCount) ch")
    }

    private func restart() {
        guard isOpen else { return }
        DebugLog.log("recorder: input changed, reopening")
        stopEngine()
        do { try startEngine() } catch {
            DebugLog.log("recorder: reopen failed: \(error.localizedDescription)")
            onLost?()
        }
    }

    private func stopEngine() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        #if DEBUG
        feedTimer?.cancel(); feedTimer = nil
        if AppInfo.feedPath != nil { engine.stop(); return }
        #endif
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    // MARK: - 溜める

    func beginCapture() {
        locked {
            samples.removeAll(keepingCapacity: true)
            autoGain.begin()
            capturing = true
        }
    }

    func endCapture() {
        locked {
            guard capturing else { return }
            capturing = false
            levelValue = 0
            autoGain.save()
        }
    }

    /// 溜めた音を捨てる（文字にし終えたら残さない）
    func discard() { locked { samples = [] } }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard locked({ capturing }), let converter else { return }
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
        guard err == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        ingest(UnsafeMutableBufferPointer(start: ch, count: Int(out.frameLength)))
    }

    private func ingest(_ p: UnsafeMutableBufferPointer<Float>) {
        locked {
            guard capturing else { return }
            autoGain.apply(p)
            var sum: Float = 0
            for v in p { sum += v * v }
            let rms = (sum / Float(p.count)).squareRoot()
            levelValue = min(1, rms * 8)
            peakValue = max(peakValue, rms)
            samples.append(contentsOf: p)
        }
    }

    // MARK: - 試験用

    #if DEBUG
    private var feedTimer: DispatchSourceTimer?

    /// マイクの代わりに音声ファイルを実時間で流す。溜め始めるたびに頭から流す。
    /// 本物と同じくバックグラウンドで動き続けられるように、無音を再生しておく
    private func startFeed(_ path: String) throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw AppError("feed: buffer")
        }
        try file.read(into: buf)
        let all = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: target)
        let silence = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_000)!
        silence.frameLength = 16_000
        try engine.start()
        player.scheduleBuffer(silence, at: nil, options: .loops)
        player.play()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "oilvoice.feed"))
        t.schedule(deadline: .now(), repeating: 0.1)
        t.setEventHandler { [weak self] in
            guard let self, self.locked({ self.capturing }) else { return }
            let i = self.count
            var part = i < all.count ? Array(all[i..<min(all.count, i + 1600)]) : [Float](repeating: 0, count: 1600)
            part.withUnsafeMutableBufferPointer { self.ingest($0) }
        }
        t.resume()
        feedTimer = t
    }
    #endif
}
