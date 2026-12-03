import AppKit
import Foundation

/// 精度の評価。フォルダの中の「音声ファイル＋同じ名前の .txt（正解）」を、マイクの代わりに実際の入力と同じ流れで認識し、
/// CER（文字誤り率）を出す。結果は標準出力と <フォルダ>/results/<日時>.tsv に書き、終わったらアプリを終了する。
///
///   OILVOICE_EVAL=<フォルダ>     評価する
///   OILVOICE_FEED_SPEED=4        流す速さ（既定 4 倍。1 で実時間）
///   OILVOICE_ALPHA / OILVOICE_GUARD=0 / OILVOICE_NO_DICT=1  辞書の強さ・ガード・辞書なしで比べる
final class Evaluator {
    struct Item { let audio: URL; let reference: String }
    struct Row { let name: String; let reference: String; let hypothesis: String; let edits: Int; let length: Int; let seconds: Double }

    static let audioExtensions: Set<String> = ["wav", "aiff", "aif", "m4a", "mp3", "flac", "caf"]

    private let dictation: DictationController
    private let directory: URL
    private let speed: Double
    private var items: [Item] = []
    private var rows: [Row] = []
    private var index = 0
    private var startedAt = Date()
    private var watchdog: DispatchWorkItem?
    private var strongSelf: Evaluator?

    init(dictation: DictationController, directory: String) {
        self.dictation = dictation
        self.directory = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
        speed = ProcessInfo.processInfo.environment["OILVOICE_FEED_SPEED"].flatMap(Double.init) ?? 4
    }

    func run() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        items = files.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                let txt = url.deletingPathExtension().appendingPathExtension("txt")
                guard let ref = try? String(contentsOf: txt, encoding: .utf8) else { return nil }
                return Item(audio: url, reference: ref.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        guard !items.isEmpty else {
            out("評価する音声がありません: \(directory.path)（音声ファイルと、同じ名前の .txt に正解を置いてください）")
            NSApp.terminate(nil)
            return
        }
        out("評価：\(items.count) 件 ・ \(settingsSummary)")
        strongSelf = self
        dictation.onResult = { [weak self] text in self?.finish(text) }
        next()
    }

    private var settingsSummary: String {
        let env = ProcessInfo.processInfo.environment
        let s = AppSettings.shared
        let dict = env["OILVOICE_NO_DICT"] != nil ? 0 : s.dictionary.filter(\.boost).count
        let alpha = env["OILVOICE_ALPHA"].flatMap(Double.init) ?? s.keywordsAlpha
        return "model \(s.modelVariant.rawValue), 辞書 \(dict) 語, alpha \(alpha), guard \(env["OILVOICE_GUARD"] != "0"), "
            + "フィラー除去 \(s.removeFillers), 速さ \(speed)x"
    }

    private func next() {
        guard index < items.count else { report(); return }
        let item = items[index]
        startedAt = Date()
        // 流し終えて確定するまでが長すぎたら、空の結果として次へ進む
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.out("  タイムアウト: \(item.audio.lastPathComponent)")
            self.dictation.cancel()
            self.finish("")
        }
        watchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: w)
        dictation.startFeeding(item.audio, speed: speed)
    }

    private func finish(_ hypothesis: String) {
        watchdog?.cancel()
        guard index < items.count else { return }
        let item = items[index]
        let ref = Array(Self.normalize(item.reference))
        let hyp = Array(Self.normalize(hypothesis))
        let row = Row(name: item.audio.deletingPathExtension().lastPathComponent, reference: item.reference, hypothesis: hypothesis,
                      edits: Self.editDistance(ref, hyp), length: ref.count, seconds: Date().timeIntervalSince(startedAt))
        rows.append(row)
        let cer = row.length > 0 ? Double(row.edits) / Double(row.length) * 100 : 0
        out(String(format: "  %@  CER %5.1f%%  %@", row.name, cer, hypothesis))
        index += 1
        // 前の入力の後片付け（認識キューの上）が終わってから次を始める
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.next() }
    }

    private func report() {
        let edits = rows.reduce(0) { $0 + $1.edits }
        let length = rows.reduce(0) { $0 + $1.length }
        let cer = length > 0 ? Double(edits) / Double(length) * 100 : 0
        out(String(format: "全体 CER %.2f%%（%d / %d 文字、%d 件）", cer, edits, length, rows.count))

        let resultsDir = directory.appendingPathComponent("results", isDirectory: true)
        try? FileManager.default.createDirectory(at: resultsDir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = resultsDir.appendingPathComponent("\(f.string(from: Date())).tsv")
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        var tsv = "# \(settingsSummary)\n# 全体 CER \(String(format: "%.2f", cer))%\nname\tcer\tedits\tlength\treference\thypothesis\n"
        for r in rows {
            let c = r.length > 0 ? Double(r.edits) / Double(r.length) * 100 : 0
            tsv += "\(r.name)\t\(String(format: "%.1f", c))\t\(r.edits)\t\(r.length)\t\(clean(r.reference))\t\(clean(r.hypothesis))\n"
        }
        try? tsv.write(to: url, atomically: true, encoding: .utf8)
        out("→ \(url.path)")
        strongSelf = nil
        NSApp.terminate(nil)
    }

    private func out(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }

    // MARK: - CER

    /// 比べる前にそろえる：全角半角（NFKC）・大文字小文字をそろえ、句読点・記号・空白を除く。
    /// 句読点の付け方はモデルと正解の書き手で揺れるので、文字の誤りだけを数える
    static func normalize(_ s: String) -> [Character] {
        let t = s.precomposedStringWithCompatibilityMapping.lowercased()
        return t.filter { c in
            !c.unicodeScalars.allSatisfy { u in
                CharacterSet.punctuationCharacters.contains(u) || CharacterSet.symbols.contains(u)
                    || CharacterSet.whitespacesAndNewlines.contains(u)
            }
        }.map { $0 }
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }
}
