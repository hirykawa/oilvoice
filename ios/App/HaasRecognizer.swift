import CoreML
import Foundation
import HaasCoreML

/// 公式の Core ML 版 Haas-ja-v1.5 で認識する。エンコーダは Neural Engine、残りは CPU で動く。
/// GPU は使わない（iOS はバックグラウンドのアプリに GPU を使わせないため）。
final class HaasRecognizer: SpeechRecognizer {
    private let directory: URL
    private var asr: HaasTranscriber?
    private var vocabulary: (keywords: String, value: Vocabulary?) = ("", nil)

    /// 読み込んでおくエンコーダの窓（mel フレーム。5・10・20 秒）。30 秒の窓は使わないので、メモリに載せない
    private static let windows = [512, 1008, 2000]

    init(directory: URL) { self.directory = directory }

    var id: String { directory.path }

    /// 読み込んで、一度空の音声で動かしておく。端末で初めて読むときは、Neural Engine 向けの変換に 1 分ほどかかる
    func load() throws {
        guard asr == nil else { return }
        let dir = directory
        asr = try blocking {
            let asr = try await HaasTranscriber.load(directory: dir, computeUnits: .cpuAndNeuralEngine)
            try await asr.prepare(windows: Self.windows)
            return asr
        }
    }

    func transcribe(_ samples: UnsafeBufferPointer<Float>, keywords: String, mode: String) throws -> String {
        guard let asr else { throw AppError("モデルが読み込まれていません") }
        if vocabulary.keywords != keywords { vocabulary = (keywords, Self.parse(keywords)) }
        let audio = Array(samples), words = vocabulary.value
        return try blocking { try await asr.transcribe(audio, mode: mode, vocabulary: words) }
    }

    /// `表記=読み,読み` の行を語彙にする。使えない行があっても、残りは使う
    private static func parse(_ keywords: String) -> Vocabulary? {
        let lines = keywords.split(separator: "\n").map(String.init).filter { (try? Vocabulary.parse([$0])) != nil }
        guard !lines.isEmpty else { return nil }
        return try? Vocabulary.parse(lines)
    }

    /// 非同期の処理を、終わるまで待つ。認識は専用のキューで 1 つずつ行うので、そのスレッドを止めてよい
    private func blocking<T>(_ work: @escaping () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Swift.Result<T, Error>!
        nonisolated(unsafe) let work = work
        Task.detached(priority: .userInitiated) {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try result.get()
    }
}
