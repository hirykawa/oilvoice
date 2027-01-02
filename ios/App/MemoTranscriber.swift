@preconcurrency import AVFoundation
import HaasCoreML

/// 音声を一度に展開せず、2 秒分ずつモノラル 16 kHz に変換する。
private final class MemoReader {
    let file: AVAudioFile
    let converter: AVAudioConverter
    let input: AVAudioPCMBuffer
    let output: AVAudioPCMBuffer
    let duration: Double
    private var readError: Error?
    private var finished = false

    init(url: URL) throws {
        var error: NSError?
        var result: Result<AVAudioFile, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
            result = Result { try AVAudioFile(forReading: local) }
        }
        guard error == nil, let file = try? result?.get(), file.length > 0 else {
            throw AppError("音声を開けません。ボイスメモの共有オプションで「レンダリング済み」を選び、もう一度共有してください。")
        }
        let source = file.processingFormat
        guard source.sampleRate > 0, source.channelCount > 0,
              let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 8192),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 32_000) else {
            throw AppError("この音声の形式には対応していません。M4A または WAV をお試しください。")
        }
        if source.channelCount > 1 { converter.downmix = true }
        self.file = file
        self.converter = converter
        self.input = input
        self.output = output
        duration = Double(file.length) / source.sampleRate
    }

    func next() throws -> [Float]? {
        if finished { return nil }
        output.frameLength = 0
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] count, flag in
            // AVAudioFile は末尾でさらに read すると、空のバッファを返さず例外になることがある。
            guard file.framePosition < file.length else {
                flag.pointee = .endOfStream
                return nil
            }
            do {
                try file.read(into: input, frameCount: min(count, input.frameCapacity))
                if input.frameLength > 0 {
                    flag.pointee = .haveData
                    return input
                }
            } catch { readError = error }
            flag.pointee = .endOfStream
            return nil
        }
        if readError != nil || error != nil { throw AppError("録音を最後まで読み込めませんでした。ファイルを確認してください。") }
        finished = status == .endOfStream
        guard status != .error, let data = output.floatChannelData?[0],
              finished || output.frameLength > 0 else { throw AppError("録音の読み込みが途中で止まりました。") }
        if output.frameLength == 0 { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
    }
}

enum MemoTranscriber {
    /// 本体のファイル処理が終わればモデルも解放する。キーボードのキャッシュとは独立。
    static func run(url: URL, settings: KeyboardPreferences, voice: [Float]?,
                    update: @MainActor (Double, Double, String) -> Void) async throws -> String {
        guard let directory = Link.keyboardModel, CoreMLModel.isInstalled else {
            throw AppError("ホームの「使う準備」で音声認識モデルを取得してください。")
        }
        let reader = try MemoReader(url: url)
        try Task.checkCancellation()
        let asr = try await HaasTranscriber.load(directory: directory, computeUnits: .cpuAndNeuralEngine)
        // 512 フレームのモデルだけを使い、区間の終わりはなるべく静かな位置に合わせる。
        let session = try LiveSession(transcriber: asr, method: .draft,
            mode: settings.transcriptMode.rawValue, speakerEmbedding: voice, vocabulary: settings.vocabulary,
            phrases: PhraseConfig(pauseSeconds: 0.8, maxSeconds: 4.8, cutSearchSeconds: 1,
                                  minAudioSeconds: 0.3, minSpeechSeconds: 0.1), readInterval: nil)
        var count = 0, samples = 0
        var text = ""
        var end: Double = 0
        func appendPhrases() -> String {
            var added = ""
            for phrase in session.phrases.dropFirst(count) {
                let part = TextFormatter.clean(phrase.text, settings: settings)
                if !part.isEmpty {
                    let last = added.last ?? text.last
                    if last != nil, phrase.startSeconds - end >= 0.8 {
                        added += "\n"
                    } else if let last, last.isASCII && last.isLetter,
                              let first = part.first, first.isASCII && first.isLetter {
                        added += " "
                    }
                    added += part
                    end = phrase.endSeconds
                }
                count += 1
            }
            text += added
            return added
        }
        while let chunk = try reader.next() {
            try Task.checkCancellation()
            try session.push(chunk)
            while try await session.step() { try Task.checkCancellation() }
            samples += chunk.count
            let added = appendPhrases()
            await update(Double(samples) / 16000, reader.duration, added)
        }
        try Task.checkCancellation()
        _ = try await session.flush()
        try Task.checkCancellation()
        _ = appendPhrases()
        guard !text.isEmpty else { throw AppError("声を聞き取れませんでした。録音内容を確認してください。") }
        return TextFormatter.finalize(text, settings: settings)
    }
}
