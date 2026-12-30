import Foundation

/// 録音を区切りながら認識する（1 回の音声入力ごとに作る）。
/// SpeechEngine の queue の上だけで作り、使う。
final class LiveTranscriber {
    struct Update {
        /// 固定した文字（確定した文と、区切りまでまとめて認識した文）
        let fixed: String
        /// まだ変わりうる末尾
        let tail: String
        /// 「送信して」で言い終えて息継ぎしたので、自動で送信する
        let autoSend: Bool
    }

    /// 認識の進め方の調整。既定は、GPU で認識が一瞬で終わる Mac 版のもの
    struct Tuning {
        /// 文の長さがこの秒数を超えていれば、息継ぎでそこまでを確定する。nil なら息継ぎでは確定しない
        var commitAtPauseAfter: Double?
        /// 息継ぎがなくても、この秒数を超えたら途中で確定する
        var maxUnit = 20.0
        /// 話し終えたとき、最後の息継ぎまで認識済みなら、認識し直さずにそれを使う
        var reusesLastPause = false

        /// CPU で認識する iPhone 版。話し終えてから認識し直す長さを短くして、待ち時間を縮める
        static let cpu = Tuning(commitAtPauseAfter: 6, maxUnit: 12, reusesLastPause: true)
        /// Neural Engine で認識する iPhone 版。1 回の認識が 20 秒の窓に収まる長さで区切る
        static let neuralEngine = Tuning(commitAtPauseAfter: 10, maxUnit: 18, reusesLastPause: true)
    }

    private let tuning: Tuning
    /// 話している途中の認識を打ち切る合図（finish の認識は打ち切らない）
    private let stop: SpeechEngine.StopSignal?
    /// fixedText が、ここまでの文全体を認識したものなら、その終わり。違えば 0
    private var sentenceEnd = 0
    /// 認識が失敗していれば、その理由（打ち切りは含めない）
    private(set) var failure: Error?

    private let engine: SpeechEngine
    private let recorder: AudioRecorder
    private let settings: AppSettings
    private var detector: SpeechEngine.LiveDetector?
    /// 認識で出やすくする語。画面の語が届いたら差し替える
    var keywords: String
    private let alpha: Double
    private let guardKeywords: Bool

    private var pushed = 0
    private var committedParts: [String] = []
    private var committedEnd = 0
    private var lastPartialAt = 0
    private var fixedText = ""
    private var pauses: [Int] = []
    private var lastVoice = 0
    private var chunkEnd = 0
    private var tailText = ""
    private var lastLoggedHalfSecond = -1
    /// 声が止んだ時点で（区間が決まる前に）文全体を認識し直したところ。end は文の終わり、heard はそのとき届いていた音声の長さ（ログ用）
    private var earlyPause: (end: Int, heard: Int)?
    /// 末尾の認識で言葉が出た、その音声の終わり。VAD が拾えなかった小さな声も、表示に出したなら確定に含める
    private var heardUntil = 0

    init(engine: SpeechEngine, recorder: AudioRecorder, settings: AppSettings, keywords: String, alpha: Double, guardKeywords: Bool,
         tuning: Tuning = Tuning(), stop: SpeechEngine.StopSignal? = nil) {
        self.tuning = tuning
        self.stop = stop
        self.engine = engine
        self.recorder = recorder
        self.settings = settings
        self.keywords = keywords
        self.alpha = alpha
        self.guardKeywords = guardKeywords
        do { detector = try SpeechEngine.LiveDetector(engine: engine) }
        catch { DebugLog.log("detector failed: \(error.localizedDescription)") }
    }

    /// 話している途中に何度も呼ぶ
    func step() -> Update { process(final: false) }

    /// 録音を止めた後に一度だけ呼ぶ。まだ切れ目が来ていない文もまとめて認識し直した、最終の文字を返す
    func finish() -> String {
        let text = process(final: true).fixed
        detector = nil
        guard text.isEmpty, recorder.count > SpeechEngine.sampleRate / 2 else { return text }
        // VAD が拾わなかったときは全体をそのまま認識
        let all = recorder.slice(0)
        guard let t = try? all.withUnsafeBufferPointer({ try engine.transcribeOnQueue($0, keywords: keywords, alpha: alpha, guardKeywords: guardKeywords) }) else { return "" }
        return TextFormatter.clean(t, settings: settings)
    }

    /// 認識の進め方
    /// - 話している途中：約 3 秒ごとに静かな瞬間で区切り、「文の頭からそこまで」をまとめて認識して表示を固定（fixedText）。
    ///   その間に 0.2 秒ごとに認識し直すのは、区切りより後ろの末尾（tail）だけ。
    /// - 文の切れ目（VAD が息継ぎを検出）：その文の音声全体をまとめて認識し直して表示を更新する。
    ///   声が止んだ時点で（無音が続いて区間が決まるのを待たずに）認識し直し、同じ区間が決まったらもう一度は認識しない。
    /// - 確定（final）：まだ切れ目が来ていない文も、まとめて認識し直す。
    private func process(final: Bool) -> Update {
        guard let detector else { return Update(fixed: "", tail: "", autoSend: false) }
        let sr = SpeechEngine.sampleRate
        let n = recorder.count
        if n > pushed {
            let chunk = recorder.slice(pushed, n)
            chunk.withUnsafeBufferPointer { detector.push($0) }
            pushed = n
        }
        if final { detector.end() }

        /// これより短い音声は認識しない
        let minAudio = sr * 3 / 10
        /// 秒 → サンプルの位置（ログ用はその逆）
        func sample(_ seconds: Double) -> Int { Int(seconds * Double(sr)) }
        func seconds(_ samples: Int) -> Double { Double(samples) / Double(sr) }

        func recognize(_ from: Int, _ to: Int) -> String {
            guard to - from > minAudio else { return "" }
            let audio = recorder.slice(from, to)
            do {
                let t = try audio.withUnsafeBufferPointer { try engine.transcribeOnQueue($0, keywords: keywords, alpha: alpha, guardKeywords: guardKeywords, stop: final ? nil : stop) }
                return TextFormatter.clean(t, settings: settings)
            } catch {
                if !(error is CancellationError) {
                    if failure == nil { DebugLog.log("recognition failed: \(error)") }
                    failure = error
                }
                return ""
            }
        }
        /// 途中の認識が打ち切られたか。このときの結果は使わず、finish に任せる
        func stopped() -> Bool { !final && stop?.isFired == true }

        /// committedEnd 〜 end を丸ごと認識し直して確定する（長くなったときと、最後だけ）
        func commit(until end: Int, why: String) {
            let c = recognize(committedEnd, end)
            if stopped() { return }
            settle(c, until: end, why: why)
        }

        /// committedEnd 〜 end の文字を c に決める
        func settle(_ c: String, until end: Int, why: String) {
            if !c.isEmpty { committedParts.append(c) }
            DebugLog.log(String(format: "commit %.1f-%.1fs (%@): ", seconds(committedEnd), seconds(end), why) + DebugLog.userText(c))
            committedEnd = end
            chunkEnd = end
            sentenceEnd = 0
            fixedText = ""
            tailText = ""
            lastPartialAt = 0
            pauses.removeAll { $0 <= end }
        }

        /// committedEnd 〜 end の文全体を認識し直して表示を更新する（確定はしない）
        func refreshSentence(until end: Int, log: String) {
            let t = recognize(committedEnd, end)
            if stopped() { return }
            fixedText = t
            sentenceEnd = end
            chunkEnd = end
            tailText = ""
            lastPartialAt = n
            DebugLog.log(log + DebugLog.userText(fixedText))
        }

        /// 息継ぎまで認識し終えた文が十分に長ければ、そのまま確定する
        func settleAtPause() {
            guard let min = tuning.commitAtPauseAfter, !stopped(), !fixedText.isEmpty,
                  seconds(sentenceEnd - committedEnd) >= min else { return }
            settle(fixedText, until: sentenceEnd, why: "pause")
        }

        // 息継ぎ（VAD の区間の終わり）は確定には使わず、区切り候補と「声がしていた位置」として覚える
        var regionEnd: Int?
        for (_, e) in detector.takeNewRegions() {
            let b = min(n, sample(e))
            lastVoice = max(lastVoice, b)
            if b > committedEnd { pauses.append(b) }
            regionEnd = b
        }
        let speaking = detector.speakingStart()
        /// 決まった区間の終わり。今は話していない（息継ぎした）ときだけ
        let breathedAt = speaking == nil ? regionEnd : nil
        // 話し中の区間で声が止んでいれば、このまま静かなときの区間の終わり（無音が 350 ms 続くのを待たずにわかる）。
        // 終わりには後ろの余白（150 ms）が入るので、その音声が届くまでは使わない（すぐ声が戻ることも多い）
        let ending = speaking == nil ? nil : detector.speakingEnd().map(sample).flatMap { $0 <= n ? $0 : nil }
        if speaking != nil { lastVoice = ending ?? n }
        if n / (sr / 2) != lastLoggedHalfSecond {
            lastLoggedHalfSecond = n / (sr / 2)
            DebugLog.log(String(format: "tick: %.1fs audio, unit %.1fs, tail %.1fs, peakRMS %.4f, gain %.0f, speaking %@", seconds(n), seconds(n - committedEnd), seconds(n - chunkEnd), recorder.takePeak(), recorder.gain, speaking.map { String(format: "%.2f", $0) } ?? "no"))
        }

        if final {
            // 話し終わってからの無音は含めない（増幅した雑音から言葉をでっち上げないように）。
            // ただし表示に出した言葉（VAD が声と見なさなかった小さな声でも）は落とさない
            let voiceEnd = max(lastVoice + sr * 2 / 5, heardUntil)
            let end: Int
            if voiceEnd > committedEnd { end = min(n, voiceEnd) }
            else if committedParts.isEmpty { end = n }   // VAD が一度も声を拾わなかったときの保険
            else { end = committedEnd }
            let spoken = max(lastVoice, heardUntil)
            if tuning.reusesLastPause, sentenceEnd > committedEnd, !fixedText.isEmpty, spoken <= sentenceEnd + sr / 20 {
                settle(fixedText, until: end, why: "final, already recognized")
            } else if end > committedEnd { commit(until: end, why: "final") }
        } else {
            // 長くなりすぎたら（maxUnit 秒）、手前の息継ぎ（なければいちばん静かな瞬間）までを確定する
            if n - committedEnd > sample(tuning.maxUnit) {
                let cut = pauses.last(where: { $0 - committedEnd >= sr * 5 && $0 < n - sr / 2 })
                    ?? quietestPoint(from: committedEnd + sample(tuning.maxUnit / 2), to: n - sr)
                commit(until: cut, why: "long")
            }
            if let b = ending, b != earlyPause?.end, b - committedEnd > minAudio {
                // 声が止んだら、区間が決まるのを待たずに認識し直す
                earlyPause = (end: b, heard: n)
                refreshSentence(until: b, log: String(format: "pause (early, %.0f ms after the voice stopped): ", seconds(n - b) * 1000))
            } else if let r = breathedAt, let early = earlyPause, abs(r - early.end) < sr / 50 {
                // 声が止んだ時点で認識し直したのと同じ区間が決まった。もう一度は認識しない
                DebugLog.log(String(format: "region matches the early pause, %.0f ms later", seconds(n - early.heard) * 1000))
                earlyPause = nil
                settleAtPause()
            } else if breathedAt != nil, n - committedEnd > minAudio {
                earlyPause = nil
                refreshSentence(until: n, log: "pause: ")
                settleAtPause()
            } else if n - chunkEnd > sr * 3 {
                // 末尾が 3 秒を超えたら、静かな瞬間で区切り、頭からそこまでをまとめて認識して固定
                let cut = quietestPoint(from: chunkEnd + sr * 2, to: n - sr * 3 / 10)
                let t = recognize(committedEnd, cut)
                if !stopped() {
                    fixedText = stripPeriod(t)
                    sentenceEnd = 0
                    chunkEnd = cut
                    lastPartialAt = 0
                    DebugLog.log("fixed: " + DebugLog.userText(fixedText))
                }
            }
            // 末尾だけを認識し直す（声が止んでいる間は、無音を認識しない）
            if ending != nil {
                tailText = ""
            } else if n - chunkEnd > sr / 4, n - lastPartialAt >= sr / 5 {
                tailText = recognize(chunkEnd, n)
                lastPartialAt = n
                if !tailText.isEmpty { heardUntil = max(heardUntil, n) }
            } else if n - chunkEnd <= sr / 4 {
                tailText = ""
            }
        }

        // つなぎ目に句点は足さない（句読点はモデルが文全体を見て付けたものだけ）
        let fixed = TextFormatter.concat(committedParts + [fixedText])
        let tail = final ? "" : tailText
        // 「送信して」で言い終えて息継ぎしたら、自動で送信
        var autoSend = false
        if !final, breathedAt != nil, tail.isEmpty, settings.autoSendEnabled {
            autoSend = TextFormatter.extractSendCommand(fixed, settings: settings).1
        }
        return Update(fixed: fixed, tail: tail, autoSend: autoSend)
    }

    /// 文の途中で区切ったので、末尾の句点は外す
    private func stripPeriod(_ s: String) -> String {
        var t = s
        while let l = t.last, "。．.".contains(l) { t.removeLast() }
        return t
    }

    /// [from, to) の中で、いちばん静かな 0.1 秒の中心（単語の途中で切らないため）。後ろ寄りを少し優先する
    private func quietestPoint(from: Int, to: Int) -> Int {
        let audio = recorder.slice(from, to)
        let frame = 1600, hop = 320
        guard audio.count > frame else { return to }
        var best = to, bestScore = Float.greatestFiniteMagnitude
        var i = 0
        while i + frame <= audio.count {
            var e: Float = 0
            for j in i..<(i + frame) { e += audio[j] * audio[j] }
            // 後ろほど少し有利に（なるべく長く確定して、窓を短く保つ）
            let score = e * (1.2 - 0.4 * Float(i) / Float(audio.count))
            if score < bestScore { bestScore = score; best = from + i + frame / 2 }
            i += hop
        }
        return best
    }
}
