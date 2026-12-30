import Foundation

/// speech.cpp の代わりに使う認識の実行方法（iPhone 版の Core ML）。SpeechEngine の queue の上だけで呼ばれる
protocol SpeechRecognizer: AnyObject {
    /// 同じモデルかを見分ける名前
    var id: String { get }
    func load() throws
    func transcribe(_ samples: UnsafeBufferPointer<Float>, keywords: String, mode: String) throws -> String
}

/// speech.cpp（MIT）の C API を包む。認識モデル Haas-ja-v1.5 と Silero VAD を1つずつ持つ。
/// speech.cpp のモデルは同時に1リクエストしか処理しないので、呼び出しはすべて `queue` に直列化する。
final class SpeechEngine {
    static let shared = SpeechEngine()
    static let sampleRate = 16_000

    let queue = DispatchQueue(label: "oilvoice.asr", qos: .userInitiated)
    private var vad: OpaquePointer?
    private(set) var loadedPath: String?
    /// speech.cpp の代わりに認識するもの（あれば asr は読み込まない）
    private var recognizer: SpeechRecognizer?

    private let flagLock = NSLock()
    private var loadedFlag = false
    /// 読み込み済みか（認識キューを待たずに読める）
    var isLoaded: Bool { flagLock.lock(); defer { flagLock.unlock() }; return loadedFlag }
    private func setLoaded(_ v: Bool) { flagLock.lock(); loadedFlag = v; flagLock.unlock() }

    /// 認識のしかた。設定が変わるたびにメインスレッドから入れ、認識のたびに読む
    struct Options: Equatable {
        /// "verbatim"（話したとおり）か "intended"（フィラーや言い直しを除いた、言いたかった文）
        var transcriptMode = "verbatim"
        /// フォーカスモードで追う声（声紋のファイル）。nil なら誰の声も追わない
        var voicePath: String?
    }
    private var optionsValue = Options()
    var options: Options {
        get { flagLock.lock(); defer { flagLock.unlock() }; return optionsValue }
        set { flagLock.lock(); optionsValue = newValue; flagLock.unlock() }
    }
    #if os(macOS)
    private var asr: OpaquePointer?
    /// モデルに加えた声：声紋ファイル（パスと更新日時）→ 声の名前。`queue` の上だけで触る。
    /// speech.cpp には声を外す API がないので、登録し直したら別の名前で加える
    private var addedVoices: [String: String] = [:]
    #endif

    private static func check(_ status: speech_status, _ what: String) throws {
        if status.rawValue < 0 {
            let detail = speech_last_error().map { String(cString: $0) } ?? ""
            let name = String(cString: speech_status_name(status))
            throw AppError("\(what): \(name) \(detail)")
        }
    }

    #if os(macOS)
    /// モデルを読み込む（既に同じものを読んでいれば何もしない）。既定では GPU（Metal）を使い、起動時にウォームアップする。
    /// `cpuThreads` を渡すと CPU で動かす
    func load(asrPath: String, vadPath: String, cpuThreads: Int32? = nil) throws {
        try queue.sync {
            if loadedPath == asrPath, asr != nil, vad != nil { return }
            free()

            var params: OpaquePointer?
            try Self.check(speech_load_params_new(&params), "load params")
            defer { speech_load_params_free(params) }
            _ = speech_load_params_set_warmup(params, 1)
            if let cpuThreads {
                _ = speech_load_params_set_device(params, "cpu")
                _ = speech_load_params_set_threads(params, cpuThreads)
            }

            var a: OpaquePointer?
            try Self.check(speech_model_load(asrPath, params, &a), "音声認識モデルの読み込み")
            do { vad = try Self.loadVAD(vadPath) } catch {
                speech_model_free(a)
                throw error
            }
            asr = a
            loadedPath = asrPath
            setLoaded(true)
        }
    }
    #endif

    /// 認識は `recognizer` に任せ、区間検出だけを speech.cpp で行う
    func load(recognizer r: SpeechRecognizer, vadPath: String) throws {
        try queue.sync {
            if loadedPath == r.id, recognizer != nil, vad != nil { return }
            free()
            try r.load()
            vad = try Self.loadVAD(vadPath)
            recognizer = r
            loadedPath = r.id
            setLoaded(true)
        }
    }

    private static func loadVAD(_ path: String) throws -> OpaquePointer? {
        // VAD は小さいので CPU で十分（GPU の取り合いを避ける）
        var params: OpaquePointer?
        try check(speech_load_params_new(&params), "load params")
        defer { speech_load_params_free(params) }
        _ = speech_load_params_set_device(params, "cpu")
        _ = speech_load_params_set_threads(params, 1)
        var v: OpaquePointer?
        try check(speech_model_load(path, params, &v), "音声区間検出モデルの読み込み")
        return v
    }

    func unload() {
        setLoaded(false)
        queue.sync { free() }
    }

    /// 読み込んだものをすべて手放す（queue の上で呼ぶ）
    private func free() {
        setLoaded(false)
        if let v = vad { speech_model_free(v); vad = nil }
        recognizer = nil
        #if os(macOS)
        if let a = asr { speech_model_free(a); asr = nil }
        addedVoices = [:]
        #endif
        loadedPath = nil
    }

    // MARK: - 認識（queue の上で呼ぶ）

    /// 進んでいる認識を、ほかのスレッドから打ち切るための合図。一度送ると、この合図を渡した認識はその後もすべてやめる
    final class StopSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private var request: OpaquePointer?

        var isFired: Bool { lock.lock(); defer { lock.unlock() }; return fired }

        func fire() {
            lock.lock(); defer { lock.unlock() }
            fired = true
            if let request { speech_request_cancel(request) }
        }

        /// 認識を始める前に登録する。すでに合図が送られていれば false
        fileprivate func attach(_ r: OpaquePointer?) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !fired else { return false }
            request = r
            return true
        }

        fileprivate func detach() { lock.lock(); request = nil; lock.unlock() }
    }

    /// 16 kHz モノラルの音声を認識する。`queue` 上から呼ぶこと。
    /// `stop` で打ち切られたときは CancellationError を投げる。
    /// `guardKeywords`：語彙ブーストで変わった箇所は、辞書の語を丸ごと含むときだけ採る（speech.cpp の既定も true）
    func transcribeOnQueue(_ samples: UnsafeBufferPointer<Float>, keywords: String, alpha: Double, guardKeywords: Bool = true,
                           stop: StopSignal? = nil) throws -> String {
        // 20 ms 未満は受け付けないので、短すぎるものは空とする
        guard samples.count >= Self.sampleRate / 20 else { return "" }
        if let recognizer {
            if stop?.isFired == true { throw CancellationError() }
            return try recognizer.transcribe(samples, keywords: keywords, mode: options.transcriptMode)
        }
        #if os(macOS)
        guard let asr else { throw AppError("モデルが読み込まれていません") }
        var req: OpaquePointer?
        try Self.check(speech_request_new(asr, &req), "request")
        defer { speech_request_free(req) }
        try Self.check(speech_request_set_audio(req, samples.baseAddress, samples.count, Int32(Self.sampleRate)), "audio")
        if !keywords.isEmpty {
            try Self.check(speech_request_set_string(req, SPEECH_OPT_KEYWORDS, keywords), "keywords")
            try Self.check(speech_request_set_float(req, SPEECH_OPT_KEYWORDS_ALPHA, alpha), "keywords_alpha")
            try Self.check(speech_request_set_bool(req, SPEECH_OPT_KEYWORDS_GUARD, guardKeywords ? 1 : 0), "keywords_guard")
        }
        let opt = options
        if opt.transcriptMode != "verbatim" {
            try Self.check(speech_request_set_string(req, SPEECH_OPT_TRANSCRIPT_MODE, opt.transcriptMode), "transcript_mode")
        }
        if let path = opt.voicePath, let name = voiceName(for: path, model: asr) {
            try Self.check(speech_request_set_string(req, SPEECH_OPT_VOICE, name), "voice")
        }
        if let stop, !stop.attach(req) { throw CancellationError() }
        let status = speech_transcribe(req)
        stop?.detach()
        if status == SPEECH_CANCELLED { throw CancellationError() }
        try Self.check(status, "認識")
        guard let result = speech_request_result(req), let t = speech_result_text(result) else { return "" }
        return String(cString: t)
        #else
        throw AppError("モデルが読み込まれていません")
        #endif
    }

    #if os(macOS)
    /// 声紋ファイルをモデルに加え（加えてあればそのまま）、その声の名前を返す。`queue` 上から呼ぶ。
    /// 加えられないときは声を追わずに認識する（入力そのものは止めない）
    private func voiceName(for path: String, model: OpaquePointer) -> String? {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(path)#\(mtime)"
        if let name = addedVoices[key] { return name }
        let name = "me\(addedVoices.count + 1)"
        do {
            try Self.check(speech_voice_add(model, name, path), "声の追加")
        } catch {
            DebugLog.log("focus: voice not added: \(error.localizedDescription)")
            return nil
        }
        addedVoices[key] = name
        DebugLog.log("focus: voice added as \(name)")
        return name
    }

    /// 録音から声紋ファイルを作る（フォーカスモードの声の登録）。`samples` は 16 kHz モノラル、0.5〜60 秒。
    /// 録音は一時ファイルにしか書かず、作り終えたら消す。残すのは声紋（192 個の数）だけ
    static func makeVoice(_ samples: [Float], modelPath: String, to out: URL) throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("oilvoice-enroll-\(UUID().uuidString)")
        let wav = tmp.appendingPathExtension("wav")
        let made = tmp.appendingPathExtension("gguf")
        defer { try? fm.removeItem(at: wav); try? fm.removeItem(at: made) }
        try writeWAV(samples, to: wav)
        var params: OpaquePointer?
        try check(speech_load_params_new(&params), "load params")
        defer { speech_load_params_free(params) }
        _ = speech_load_params_set_device(params, "cpu")
        try check(speech_voice_make(modelPath, wav.path, made.path, params), "声紋の作成")
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.moveItem(at: made, to: out)
    }

    /// 16 kHz モノラル・16 bit PCM の WAVE に書く
    private static func writeWAV(_ samples: [Float], to url: URL) throws {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        d.reserveCapacity(d.count + samples.count * 2)
        for v in samples { u16(UInt16(bitPattern: Int16(max(-1, min(1, v)) * 32767))) }
        try d.write(to: url, options: .atomic)
    }
    #endif

    func transcribe(_ samples: [Float], keywords: String, alpha: Double) throws -> String {
        try queue.sync {
            try samples.withUnsafeBufferPointer { try transcribeOnQueue($0, keywords: keywords, alpha: alpha) }
        }
    }

    /// 録音全体から話している区間を探す（ファイルの文字起こし用）
    func detectRegions(_ samples: [Float], maxSpeech: Double = 20) throws -> [(Double, Double)] {
        try queue.sync {
            guard let vad else { throw AppError("モデルが読み込まれていません") }
            var req: OpaquePointer?
            try Self.check(speech_request_new(vad, &req), "request")
            defer { speech_request_free(req) }
            try samples.withUnsafeBufferPointer {
                try Self.check(speech_request_set_audio(req, $0.baseAddress, $0.count, Int32(Self.sampleRate)), "audio")
            }
            _ = speech_request_set_float(req, SPEECH_OPT_MAX_SPEECH_DURATION_S, maxSpeech)
            try Self.check(speech_detect(req), "区間検出")
            guard let result = speech_request_result(req) else { return [] }
            var out: [(Double, Double)] = []
            for i in 0..<speech_result_segment_count(result) {
                var s = 0.0, e = 0.0
                if speech_result_segment(result, i, &s, &e, nil).rawValue >= 0 { out.append((s, e)) }
            }
            return out
        }
    }

    // MARK: - 届いた音声の区間検出（ライブ入力用）

    /// 逐次の VAD。`queue` 上で使う。
    final class LiveDetector {
        private var det: OpaquePointer?
        private(set) var given = 0

        init(engine: SpeechEngine) throws {
            guard let vad = engine.vad else { throw AppError("モデルが読み込まれていません") }
            var req: OpaquePointer?
            try SpeechEngine.check(speech_request_new(vad, &req), "request")
            defer { speech_request_free(req) }
            _ = speech_request_set_int(req, SPEECH_OPT_MIN_SILENCE_DURATION_MS, 350)
            _ = speech_request_set_int(req, SPEECH_OPT_SPEECH_PAD_MS, 150)
            _ = speech_request_set_float(req, SPEECH_OPT_MAX_SPEECH_DURATION_S, 120)
            try SpeechEngine.check(speech_detection_start(req, Int32(SpeechEngine.sampleRate), &det), "検出開始")
        }

        deinit { speech_detection_free(det) }

        func push(_ samples: UnsafeBufferPointer<Float>) {
            guard samples.count > 0 else { return }
            _ = speech_detection_push(det, samples.baseAddress, samples.count)
        }

        func end() { _ = speech_detection_end(det) }

        /// まだ受け取っていない確定区間
        func takeNewRegions() -> [(Double, Double)] {
            var out: [(Double, Double)] = []
            let n = speech_detection_region_count(det)
            while given < n {
                var s = 0.0, e = 0.0
                if speech_detection_region(det, given, &s, &e).rawValue >= 0 { out.append((s, e)) }
                given += 1
            }
            return out
        }

        /// 話し中の区間の開始時刻
        func speakingStart() -> Double? {
            var s = 0.0
            var kept: Int32 = 0
            return speech_detection_speaking(det, &s, &kept) != 0 ? s : nil
        }

        /// 話し中の区間で声が止んだとき、そのまま静かなら区間が終わる時刻（無音が min_silence_duration_ms 続くのを待たずにわかる）
        func speakingEnd() -> Double? {
            var e = 0.0
            return speech_detection_ending(det, &e) != 0 ? e : nil
        }
    }
}
