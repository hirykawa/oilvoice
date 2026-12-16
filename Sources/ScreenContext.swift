import AppKit
import ScreenCaptureKit
import Vision

/// 最前面のウインドウを撮って Mac の中で OCR し、音声認識で出やすくする語（固有名詞・専門語らしいもの）を拾う。
/// 画像も文字もメモリの中だけで扱い、ディスクにも外にも出さない。
enum ScreenContext {
    // MARK: - 許可

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// 許可のダイアログを出す（一度断られていると出ないので、システム設定も開く）
    static func requestPermission() {
        if !CGRequestScreenCaptureAccess() {
            PrivacySettings.screenCapture.open()
        }
    }

    // MARK: - 撮る → 読む → 拾う

    /// 同じウインドウなら撮り直さない秒数
    private static let cacheSeconds: TimeInterval = 10
    private static let cacheLock = NSLock()
    private static var cache: [CGWindowID: (at: Date, terms: [String])] = [:]

    /// 画面に見えているウインドウから語を拾う。失敗したときは空を返す。メインスレッド以外で結果を返す。
    /// 読むのは、音声入力を始めたディスプレイだけ：「入力中のアプリのいちばん手前のウインドウ」と「そのディスプレイでいちばん上に出ているウインドウ」。
    /// ディスプレイが複数あっても、ほかのディスプレイのウインドウは読まない。
    static func collect(limit: Int, completion: @escaping ([String]) -> Void) {
        guard hasPermission else { completion([]); return }
        let targets = targetWindows(frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let windows = targets.map(\.id)
        guard !windows.isEmpty else { completion([]); return }

        Task.detached(priority: .utility) {
            let t0 = Date()
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let lists = await withTaskGroup(of: (Int, [String]).self) { group in
                for (i, id) in windows.enumerated() {
                    group.addTask { (i, await terms(windowID: id, content: content)) }
                }
                var r = [[String]](repeating: [], count: windows.count)
                for await (i, t) in group { r[i] = t }
                return r
            }
            let merged = interleave(lists, weights: targets.map(\.weight), limit: limit)
            DebugLog.log(String(format: "screen: %d windows → %d terms (%.0f ms) %@", windows.count, merged.count,
                                Date().timeIntervalSince(t0) * 1000, lists.map { "\($0.count)" }.joined(separator: "+")))
            completion(merged)
        }
    }

    /// 1 枚のウインドウから語を拾う（10 秒以内に読んだウインドウは読み直さない）
    private static func terms(windowID: CGWindowID, content: SCShareableContent?) async -> [String] {
        if let c = cacheLock.withLock({ cache[windowID] }), Date().timeIntervalSince(c.at) < cacheSeconds { return c.terms }
        guard let window = content?.windows.first(where: { $0.windowID == windowID }) else { return [] }
        do {
            let t0 = Date()
            let image = try await capture(window: window)
            let t1 = Date()
            let terms = extract(from: try recognize(image), limit: 200)
            DebugLog.log(String(format: "screen: window %u %d terms (capture %.0f ms, ocr %.0f ms, %dx%d)", windowID, terms.count,
                                t1.timeIntervalSince(t0) * 1000, Date().timeIntervalSince(t1) * 1000, image.width, image.height))
            cacheLock.withLock {
                cache = cache.filter { Date().timeIntervalSince($0.value.at) < cacheSeconds }
                cache[windowID] = (Date(), terms)
            }
            return terms
        } catch {
            DebugLog.log("screen failed (window \(windowID)): \(error.localizedDescription)")
            return []
        }
    }

    /// 語を取る割合。入力中のウインドウ : 同じディスプレイの一番上
    static let frontWeight = 3, sameDisplayWeight = 2

    /// 読むウインドウと、語を取る割合を決める。先頭は入力中のアプリのウインドウ、続いて同じディスプレイの一番上のウインドウ（別のウインドウなら）。
    /// 入力中のアプリにウインドウがないときは、マウスのあるディスプレイの一番上のウインドウを読む
    static func targetWindows(frontPID: pid_t?) -> [(id: CGWindowID, weight: Int)] {
        // CGWindowList は全部のディスプレイを通して手前から順に並ぶ
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        // 主ディスプレイを先にする
        let displays = ids.prefix(Int(count)).sorted { CGDisplayIsMain($0) != 0 && CGDisplayIsMain($1) == 0 }
            .map { ($0, CGDisplayBounds($0)) }
        let me = ProcessInfo.processInfo.processIdentifier
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

        var front: CGWindowID?
        var frontDisplay: CGDirectDisplayID?
        var top: [CGDirectDisplayID: CGWindowID] = [:]
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,   // OilVoice のパネル・設定画面は除く
                  (w[kCGWindowLayer as String] as? Int) == 0,                      // 普通のウインドウだけ（メニューバー・Dock を除く）
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.width > 120, rect.height > 80,
                  let id = w[kCGWindowNumber as String] as? CGWindowID else { continue }
            // ウインドウがいちばん多く乗っているディスプレイ
            let d = displays.max(by: { area(rect.intersection($0.1)) < area(rect.intersection($1.1)) })
                .flatMap { area(rect.intersection($0.1)) > 0 ? $0.0 : nil }
            if front == nil, pid == frontPID { front = id; frontDisplay = d }
            if let d, top[d] == nil { top[d] = id }
            if front != nil, top.count == displays.count { break }
        }
        guard let front else {
            // CGEvent の位置は CGDisplayBounds と同じ座標（左上が原点）
            let mouse = CGEvent(source: nil)?.location
            let d = mouse.flatMap { m in displays.first(where: { $0.1.contains(m) })?.0 } ?? CGMainDisplayID()
            return top[d].map { [($0, frontWeight)] } ?? []
        }
        var result: [(id: CGWindowID, weight: Int)] = [(front, frontWeight)]
        if let d = frontDisplay, let id = top[d], id != front { result.append((id, sameDisplayWeight)) }
        return result
    }

    /// 各ウインドウの語を、割合（weights）の数ずつ順番に取って並べる。どのウインドウの語も入り、入力中のウインドウの語が多くなる。
    /// あるウインドウの語が尽きたら、残りの枠はほかのウインドウの語で埋める
    static func interleave(_ lists: [[String]], weights: [Int], limit: Int) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        var next = [Int](repeating: 0, count: lists.count)
        while out.count < limit, lists.indices.contains(where: { next[$0] < lists[$0].count }) {
            for (k, l) in lists.enumerated() {
                var taken = 0
                while taken < max(1, weights[k]), next[k] < l.count, out.count < limit {
                    let t = l[next[k]]
                    next[k] += 1
                    if seen.insert(t.lowercased()).inserted { out.append(t); taken += 1 }
                }
            }
        }
        return out
    }

    private static func capture(window: SCWindow) async throws -> CGImage {
        // そのウインドウだけを撮る（手前に重なった OilVoice のパネルなどは写らない）
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        // 小さな文字も読めるように Retina の解像度で。ただし大きすぎると OCR が遅いので長辺を抑える
        let scale = CGFloat(filter.pointPixelScale)
        let maxSide: CGFloat = 3600
        let fit = min(1, maxSide / max(window.frame.width * scale, window.frame.height * scale))
        config.width = max(1, Int(window.frame.width * scale * fit))
        config.height = max(1, Int(window.frame.height * scale * fit))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// OCR の 1 行
    struct Line {
        let text: String
        let confidence: Float
        /// 文字の高さ（ピクセル）
        let height: Double
    }

    static func recognize(_ image: CGImage) throws -> [Line] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate          // 日本語は accurate でしか読めない
        req.recognitionLanguages = ["ja-JP", "en-US"]
        req.usesLanguageCorrection = false        // 固有名詞を辞書の語に寄せない
        try VNImageRequestHandler(cgImage: image).perform([req])
        let h = Double(image.height)
        return (req.results ?? []).compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            return Line(text: c.string, confidence: c.confidence, height: o.boundingBox.height * h)
        }
    }

    // MARK: - 語の抽出

    private static let katakana = try! NSRegularExpression(pattern: "[ァ-ヺ][ァ-ヺー]{2,}")
    private static let latin = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9]*(?:[-.+&][A-Za-z0-9]+)*")
    private static let kanji = try! NSRegularExpression(pattern: "[\\p{Han}々〆ヵヶ]{2,}")

    /// OCR の行から、認識を強める語を選ぶ。よく出てくる語・大きな文字の語を前にする
    static func extract(from lines: [Line], limit: Int) -> [String] {
        let usable = lines.filter { $0.confidence >= 0.3 }   // 日本語の行は 0.3・0.5・1.0 しか出ず、0.3 でもほぼ正しく読めている
        let heights = usable.map(\.height).sorted()
        let median = heights.isEmpty ? 1 : max(1, heights[heights.count / 2])

        var count: [String: Int] = [:]
        var size: [String: Double] = [:]
        var order: [String] = []
        func add(_ term: String, _ line: Line) {
            if count[term] == nil { order.append(term) }
            count[term, default: 0] += 1
            size[term] = max(size[term] ?? 0, line.height / median)
        }

        for line in usable {
            let s = line.text as NSString
            let all = NSRange(location: 0, length: s.length)
            // カタカナ 3 文字以上（長音だけで終わる「ー」は付けたまま）
            for m in katakana.matches(in: line.text, range: all) {
                let w = s.substring(with: m.range)
                guard !w.hasSuffix("ッ") else { continue }   // OCR で途中が切れたもの（「キャッ」など）
                add(w, line)
            }
            // 英数字：大文字か数字を含むもの（小文字だけの一般的な英単語は入れない）。2 文字は数字を含むときだけ（GB・OK などを除く）
            for m in latin.matches(in: line.text, range: all) {
                let w = s.substring(with: m.range)
                guard w.count >= 3 || (w.count == 2 && w.contains(where: \.isNumber)), w.count <= 32,
                      w.contains(where: { $0.isUppercase || $0.isNumber }) else { continue }
                add(w, line)
            }
            // 漢字の並び 2〜8 文字（小鳥遊・我孫子のように辞書にある固有名詞もあるので、一般語も含めて拾う）
            for m in kanji.matches(in: line.text, range: all) {
                let w = s.substring(with: m.range)
                guard w.count <= 12 else { continue }
                add(w, line)
                // 姓名がつながって読まれる（「小鳥遊翔真」）ので、3 文字以上の単語（小鳥遊）も別に入れる
                for p in words(w) where p.count >= 3 && p != w { add(p, line) }
            }
        }

        // 回数は 2 回で頭打ちにする（会話の画面では、よく出る語ほど一般語になりがち）
        func score(_ t: String) -> Double { Double(min(2, count[t] ?? 0)) + 0.5 * min(3, size[t] ?? 1) }
        return order.enumerated()
            .sorted { (a, b) in
                let (sa, sb) = (score(a.element), score(b.element))
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .prefix(limit)
            .map(\.element)
    }

    /// macOS の日本語辞書で単語に分けるトークナイザ
    private static func tokenizer(_ s: String) -> CFStringTokenizer {
        let cf = s as CFString
        return CFStringTokenizerCreate(nil, cf, CFRange(location: 0, length: CFStringGetLength(cf)),
                                       kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale)
    }

    /// macOS の日本語辞書で単語に分ける
    static func words(_ s: String) -> [String] {
        let tok = tokenizer(s)
        var out: [String] = []
        while CFStringTokenizerAdvanceToNextToken(tok) != [] {
            let r = CFStringTokenizerGetCurrentTokenRange(tok)
            out.append((s as NSString).substring(with: NSRange(location: r.location, length: r.length)))
        }
        return out
    }

    /// macOS の日本語辞書による読み（ひらがな）。読めない部分があれば nil
    static func reading(_ s: String) -> String? {
        let tok = tokenizer(s)
        var out = ""
        while CFStringTokenizerAdvanceToNextToken(tok) != [] {
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(tok, kCFStringTokenizerAttributeLatinTranscription) as? String
            else { return nil }
            let m = NSMutableString(string: latin)
            CFStringTransform(m, nil, kCFStringTransformLatinHiragana, false)
            out += m as String
        }
        // ローマ字が残った（かなにならなかった）ものは使わない
        guard !out.isEmpty, out.unicodeScalars.allSatisfy({ (0x3041...0x309F).contains($0.value) || $0 == "ー" }) else { return nil }
        return out
    }

    /// 辞書の語彙に、画面の語を足す（辞書にある語は辞書のほうを使う）
    static func mergeKeywords(_ base: String, terms: [String], dictionary: [DictionaryEntry]) -> String {
        var known = Set<String>()
        for e in dictionary {
            known.insert(e.written.lowercased())
            for r in e.readingList { known.insert(r.lowercased()) }
        }
        // 漢字を含む語には読みを付ける（読みで認識を強め、表記で書かせる。表記だけだと、音が近くても出てこない）
        let extra = terms.filter { !known.contains($0.lowercased()) }.map { t -> String in
            guard t.unicodeScalars.contains(where: { $0.properties.isIdeographic }), let r = reading(t) else { return t }
            return "\(t)=\(r)"
        }
        return ([base].filter { !$0.isEmpty } + extra).joined(separator: "\n")
    }

    // MARK: - 調整用

    /// OILVOICE_SCREEN_DUMP=windows：今の画面で、どのウインドウを読むことになるかを標準出力に出す。
    /// OILVOICE_SCREEN_PID=<pid> で、入力中のアプリを指定できる（なければ最前面のアプリ）
    static func dumpWindows() -> Never {
        let env = ProcessInfo.processInfo.environment
        let pid = env["OILVOICE_SCREEN_PID"].flatMap { pid_t($0) } ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(UInt32(ids.count), &ids, &count)
        let displays = ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) }
        displays.forEach { print("display \($0.0)\(CGDisplayIsMain($0.0) != 0 ? " (main)" : "") \($0.1)") }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        func describe(_ id: CGWindowID) -> String {
            guard let w = list.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == id }),
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { return "?" }
            let d = displays.first(where: { $0.1.contains(CGPoint(x: rect.midX, y: rect.midY)) })?.0 ?? 0
            return "\(w[kCGWindowOwnerName as String] as? String ?? "?") (pid \(w[kCGWindowOwnerPID as String] as? pid_t ?? 0)) display \(d)"
        }
        print("front pid \(pid.map(String.init) ?? "nil")")
        let targets = targetWindows(frontPID: pid)
        targets.forEach { print("read window \($0.id) weight \($0.weight): \(describe($0.id))") }
        if targets.isEmpty { print("read nothing") }
        exit(0)
    }

    /// OILVOICE_SCREEN_DUMP=<画像>：画像を OCR して拾った語を標準出力に出す（抽出の調整用）
    static func dump(path: String) -> Never {
        if path == "windows" { dumpWindows() }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            print("画像を開けません: \(path)"); exit(1)
        }
        do {
            // 1 回目は OCR のモデルの読み込みを含むので、2 回目の時間も出す（アプリでは 2 回目以降に近い）
            let t0 = Date()
            _ = try recognize(image)
            let t1 = Date()
            let lines = try recognize(image)
            if AppInfo.screenDumpLines {
                lines.forEach { print(String(format: "  [%.2f %3.0fpx] ", $0.confidence, $0.height) + $0.text) }
            }
            let terms = extract(from: lines, limit: 200)
            print(String(format: "# %d lines, %d terms, ocr %.0f ms (first %.0f ms)", lines.count, terms.count,
                         Date().timeIntervalSince(t1) * 1000, t1.timeIntervalSince(t0) * 1000))
            terms.forEach { print($0) }
            // OILVOICE_SCREEN_WAV=<音声1>:<音声2>…：画面の語あり／なしで認識して比べる
            if let wavs = AppInfo.screenDumpWavs {
                compare(wavs: wavs.split(separator: ":").map(String.init), terms: terms)
            }
            exit(0)
        } catch {
            print("OCR に失敗: \(error.localizedDescription)"); exit(1)
        }
    }

    private static func compare(wavs: [String], terms: [String]) {
        let s = AppSettings.shared
        let models = ModelManager.shared
        do {
            try SpeechEngine.shared.load(asrPath: models.path(for: s.modelVariant).path, vadPath: models.vadPath.path)
        } catch {
            print("モデルを読み込めません: \(error.localizedDescription)"); return
        }
        let limit = s.screenContextLimit
        let base = s.keywordsString
        let merged = mergeKeywords(base, terms: Array(terms.prefix(limit)), dictionary: s.effectiveDictionary)
        print("\n# keywords（\(min(limit, terms.count)) 語）\n" + merged.split(separator: "\n").suffix(min(limit, terms.count)).joined(separator: " / "))
        for wav in wavs {
            let sem = DispatchSemaphore(value: 0)
            var samples: [Float] = []
            Task.detached {
                samples = (try? await FileTranscriber.decode(URL(fileURLWithPath: wav))) ?? []
                sem.signal()
            }
            sem.wait()
            func run(_ k: String) -> (String, Double) {
                let t0 = Date()
                let text = (try? SpeechEngine.shared.transcribe(samples, keywords: k, alpha: s.keywordsAlpha)) ?? "（失敗）"
                return (text, Date().timeIntervalSince(t0) * 1000)
            }
            let (plain, tp) = run(base)
            print("\n## \((wav as NSString).lastPathComponent)")
            print(String(format: "なし（%.0f ms）: ", tp) + plain)
            // OILVOICE_SCREEN_ALPHA=2,4,8：ブーストの強さを変えて比べる
            for a in AppInfo.screenDumpAlphas + [nil] {
                let alpha = a ?? s.keywordsAlpha
                let t0 = Date()
                let text = (try? SpeechEngine.shared.transcribe(samples, keywords: merged, alpha: alpha)) ?? "（失敗）"
                print(String(format: "あり α%.1f（%.0f ms）: ", alpha, Date().timeIntervalSince(t0) * 1000) + text)
            }
        }
        // 解放しないまま exit すると、Metal の後片付けでアサートに引っかかる
        SpeechEngine.shared.unload()
    }
}
