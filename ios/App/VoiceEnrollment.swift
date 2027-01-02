@preconcurrency import AVFoundation
import SwiftUI

/// 音声スレッドから受け取った先頭チャンネルを、最大 15 秒だけメモリ上に保持する。
private final class EnrollmentAudio: @unchecked Sendable {
    let rate: Double
    private let lock = NSLock()
    private var samples = [Float]()
    private var level: Float = 0

    init(rate: Double) {
        self.rate = rate
        samples.reserveCapacity(Int(rate * 15))
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.format.sampleRate == rate else { return }
        lock.withLock {
            let count = min(Int(buffer.frameLength), Int(rate * 15) - samples.count)
            guard count > 0 else { return }
            let block = UnsafeBufferPointer(start: channel, count: count)
            samples.append(contentsOf: block)
            level = min(1, (block.reduce(Float.zero) { $0 + $1 * $1 } / Float(count)).squareRoot() * 15)
        }
    }

    var progress: (seconds: Double, level: Float) {
        lock.withLock { (Double(samples.count) / rate, level) }
    }

    func speech() throws -> [Float] {
        let audio = lock.withLock { samples }
        guard audio.count >= Int(rate * 5),
              let src = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let dst = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: src, to: dst),
              let input = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(audio.count)),
              let output = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: 16_000 * 15 + 1024) else {
            throw AppError("録音が短いか、音声を変換できませんでした。もう一度お試しください。")
        }
        input.frameLength = input.frameCapacity
        input.floatChannelData![0].update(from: audio, count: audio.count)
        var sent = false
        let status = converter.convert(to: output, error: nil) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return input
        }
        guard status != .error, let channel = output.floatChannelData?[0] else {
            throw AppError("音声を変換できませんでした。")
        }
        // ほぼ無音の登録を防ぎ、冒頭と末尾の待ち時間を取り除く。
        let pcm = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
        let active = stride(from: 0, to: pcm.count, by: 800).filter { start in
            let block = pcm[start..<min(start + 800, pcm.count)]
            return block.reduce(Float.zero) { $0 + $1 * $1 } / Float(block.count) > 0.003 * 0.003
        }
        guard active.count >= 60, let first = active.first, let last = active.last else {
            throw AppError("声が小さいか、話した時間が短すぎます。マイクに近づいてもう一度お試しください。")
        }
        return Array(pcm[first..<min(last + 800, pcm.count)])
    }
}

@MainActor
final class VoiceEnrollment: ObservableObject {
    enum Phase { case idle, downloading, requesting, recording, processing }
    @Published private(set) var voice: FocusVoice?
    @Published private(set) var unreadable = false
    @Published private(set) var ready = SpeakerModel.ready
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var seconds = 0.0
    @Published private(set) var level: Float = 0
    @Published private(set) var message: String?
    @Published private(set) var denied = false
    private var task: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var finished = false

    init() {
        do { voice = try FocusVoice.read() }
        catch {
            unreadable = true
            message = "登録した声を読み込めません。登録し直すか削除してください。"
        }
    }

    func setEnabled(_ value: Bool) {
        guard var updated = voice, phase == .idle else { return }
        updated.enabled = value
        do { try updated.save(); voice = updated; message = nil }
        catch { message = "設定を保存できませんでした。" }
    }

    func remove() {
        guard phase == .idle else { return }
        do { try FocusVoice.remove(); voice = nil; unreadable = false; message = nil }
        catch { message = "声紋を削除できませんでした。" }
    }

    func start() {
        guard task == nil else { return }
        message = nil
        denied = false
        finished = false
        seconds = 0
        phase = ready ? .requesting : .downloading
        task = Task {
            defer {
                stopMicrophone()
                phase = .idle
                task = nil
            }
            do {
                if !ready {
                    try await SpeakerModel.prepare()
                    ready = SpeakerModel.ready
                    return // 取得後に自動で録音しない
                }
                let audio = try await record()
                stopMicrophone()
                try Task.checkCancellation()
                phase = .processing
                let samples = try audio.speech()
                let values = try await SpeakerModel.enroll(samples)
                try Task.checkCancellation()
                let updated = FocusVoice(embedding: values, date: Date(), enabled: true)
                try updated.save()
                voice = updated
                unreadable = false
            } catch {
                if !Task.isCancelled {
                    message = (error as? AppError)?.message ?? "処理できませんでした。\(error.localizedDescription)"
                }
            }
        }
    }

    func finish() { if seconds >= 5 { finished = true } }

    func cancel() {
        task?.cancel()
        stopMicrophone()
    }

    private func stopMicrophone() {
        guard let engine else { return }
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        level = 0
    }

    private func record() async throws -> EnrollmentAudio {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["OILVOICE_TEST_ENROLLMENT"] == "1", let path = AppInfo.feedPath {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            let audio = EnrollmentAudio(rate: file.processingFormat.sampleRate)
            audio.append(buffer)
            phase = .recording
            seconds = audio.progress.seconds
            while !finished { try await Task.sleep(for: .milliseconds(100)) }
            return audio
        }
        #endif
        guard await AVAudioApplication.requestRecordPermission() else {
            denied = true
            throw AppError("声を登録するにはマイクを許可してください。")
        }
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        let mic = AVAudioEngine()
        let node = mic.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw AppError("マイクを使用できません。接続を確認してください。")
        }
        let audio = EnrollmentAudio(rate: format.sampleRate)
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in audio.append(buffer) }
        engine = mic
        try mic.start()
        phase = .recording
        let start = ContinuousClock.now
        while !finished {
            try await Task.sleep(for: .milliseconds(100))
            (seconds, level) = audio.progress
            if seconds >= 15 { break }
            if !mic.isRunning || start.duration(to: .now) > .seconds(20) {
                throw AppError("録音が中断されました。もう一度お試しください。")
            }
        }
        return audio
    }
}
