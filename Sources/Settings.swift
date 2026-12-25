import AppKit
import Combine
import Foundation

/// 起動のショートカット。「同じキーを素早く2回」か「修飾キー＋キー」のどちらか。
struct Hotkey: Codable, Equatable {
    enum Kind: String, Codable { case doubleTap, combo }
    var kind: Kind
    var keyCode: UInt16
    /// combo のときの修飾キー（CGEventFlags の rawValue のうち ⌘⌥⌃⇧fn）
    var modifiers: UInt64
    var label: String
    /// 修飾キーの2回押しで、左右どちらのキーでも受け付けるか（右⌃ でも左⌃ でもよい）
    var anySide: Bool = false

    init(kind: Kind, keyCode: UInt16, modifiers: UInt64, label: String, anySide: Bool = false) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
        self.anySide = anySide
    }

    // 以前の保存データには anySide がないので、無ければ false にする
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        modifiers = try c.decode(UInt64.self, forKey: .modifiers)
        label = try c.decode(String.self, forKey: .label)
        anySide = try c.decodeIfPresent(Bool.self, forKey: .anySide) ?? false
    }

    static let returnDoubleTap = Hotkey(kind: .doubleTap, keyCode: KeyCode.returnKey, modifiers: 0, label: "Return")
    static let spaceDoubleTap = Hotkey(kind: .doubleTap, keyCode: KeyCode.space, modifiers: 0, label: "Space")
    static let `default` = spaceDoubleTap

    var display: String {
        switch kind {
        case .doubleTap:
            if usesAnySide, let f = Hotkey.sideFamilies[keyCode] { return "\(f.symbol)（左右どちらでも）を2回" }
            return "\(label) を2回"
        case .combo: return Hotkey.modifierSymbols(modifiers) + label
        }
    }

    /// 左右の区別をなくせるキー（⌘⇧⌥⌃）か
    var hasSides: Bool { Hotkey.sideFamilies[keyCode] != nil }
    /// 実際に左右を区別せずに判定するか
    var usesAnySide: Bool { kind == .doubleTap && anySide && hasSides }

    /// 押されたキーがこのショートカットのキーか（左右を区別しないなら反対側も含む）
    func matchesKey(_ code: UInt16) -> Bool {
        if code == keyCode { return true }
        guard usesAnySide, let f = Hotkey.sideFamilies[keyCode] else { return false }
        return f.codes.contains(code)
    }

    /// 左右のある修飾キー：keyCode → 左右の keyCode・フラグ・記号
    static let sideFamilies: [UInt16: (codes: Set<UInt16>, flag: CGEventFlags, symbol: String)] = {
        let fams: [(Set<UInt16>, CGEventFlags, String)] = [
            ([54, 55], .maskCommand, "⌘"), ([56, 60], .maskShift, "⇧"),
            ([58, 61], .maskAlternate, "⌥"), ([59, 62], .maskControl, "⌃"),
        ]
        var r: [UInt16: (codes: Set<UInt16>, flag: CGEventFlags, symbol: String)] = [:]
        for (codes, flag, sym) in fams { for c in codes { r[c] = (codes, flag, sym) } }
        return r
    }()

    static func modifierSymbols(_ raw: UInt64) -> String {
        let f = CGEventFlags(rawValue: raw)
        var s = ""
        if f.contains(.maskControl) { s += "⌃" }
        if f.contains(.maskAlternate) { s += "⌥" }
        if f.contains(.maskShift) { s += "⇧" }
        if f.contains(.maskCommand) { s += "⌘" }
        if f.contains(.maskSecondaryFn) { s += "fn " }
        return s
    }

    static let modifierMask: UInt64 = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskShift.rawValue | CGEventFlags.maskCommand.rawValue | CGEventFlags.maskSecondaryFn.rawValue

    /// 修飾キーそのもの（右⌘など）の keyCode
    static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    static func name(forKeyCode code: UInt16, characters: String?) -> String {
        let names: [UInt16: String] = [
            36: "Return", 76: "Enter", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc",
            54: "右⌘", 55: "左⌘", 56: "左⇧", 60: "右⇧", 58: "左⌥", 61: "右⌥", 59: "左⌃", 62: "右⌃",
            63: "fn", 57: "CapsLock",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            123: "←", 124: "→", 125: "↓", 126: "↑", 102: "英数", 104: "かな",
        ]
        if let n = names[code] { return n }
        if let c = characters, !c.isEmpty { return c.uppercased() }
        return "Key\(code)"
    }
}

/// 入力欄への入れ方
enum InsertMethod: String, Codable, CaseIterable, Identifiable {
    /// 文字を載せたキーイベントで打ち込む（クリップボードを使わない）
    case type
    /// クリップボードに入れて ⌘V
    case paste
    var id: String { rawValue }
    var label: String {
        switch self {
        case .type: return "キー入力で打ち込む（クリップボードを使わない）"
        case .paste: return "貼り付け（クリップボード経由の ⌘V）"
        }
    }
}

/// 認識の書き方（Haas-ja-v1.5 の transcript_mode）
enum TranscriptMode: String, Codable, CaseIterable, Identifiable {
    case intended, verbatim
    var id: String { rawValue }
    var label: String {
        switch self {
        case .verbatim: return "話したとおりに書く"
        case .intended: return "言いたかったことを書く（「えーと」や言い直しを除く）"
        }
    }
}

/// フォーカスモードで追う、自分の声の声紋（192 個の数）。録音そのものは残さない
enum FocusVoice {
    static let url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("OilVoice/Voice/me.gguf")
    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    static var registeredAt: Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
    static func remove() { try? FileManager.default.removeItem(at: url) }
}

enum AIProvider: String, Codable, CaseIterable, Identifiable {
    case none, chatgpt
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "使わない"
        case .chatgpt: return "ChatGPT（サブスク枠）"
        }
    }
}

enum ModelVariant: String, Codable, CaseIterable, Identifiable {
    case q4_k, q5_k, q6_k, q8_0
    var id: String { rawValue }
    var fileName: String {
        switch self {
        case .q4_k: return "Haas-629M-ja-v1.5-Q4_K.gguf"
        case .q5_k: return "Haas-629M-ja-v1.5-Q5_K.gguf"
        case .q6_k: return "Haas-629M-ja-v1.5-Q6_K.gguf"
        case .q8_0: return "Haas-629M-ja-v1.5-Q8_0.gguf"
        }
    }
    var size: Int64 {
        switch self {
        case .q4_k: return 379_360_544
        case .q5_k: return 455_480_608
        case .q6_k: return 536_358_176
        case .q8_0: return 683_840_800
        }
    }
    var sha256: String {
        switch self {
        case .q4_k: return "7b3070e07c37450d1d66a9bf90d7edb7d753e653aa2f40038f57bb9fed594daf"
        case .q5_k: return "dcf8e22a351ea156bb48109c22c36e8f1b8c35c5669c5a3841679286b47e457d"
        case .q6_k: return "46d3563d5903d2fde20454fd3d61c630a9a45c5e682636fd55738da96c2dfca2"
        case .q8_0: return "33e969d6609e7f511b2bdadbbe32630ce86ec68f179c9d8ee51639d07aea294b"
        }
    }
    var label: String {
        switch self {
        case .q4_k: return "Q4_K（0.38 GB・メモリ 0.50 GiB）推奨"
        case .q5_k: return "Q5_K（0.46 GB・メモリ 0.57 GiB）"
        case .q6_k: return "Q6_K（0.54 GB・メモリ 0.64 GiB）"
        case .q8_0: return "Q8_0（0.68 GB・メモリ 0.79 GiB）"
        }
    }
}

/// UserDefaults に保存する設定。秘密情報（トークン・APIキー）は Keychain に置く。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard
    private var bag = Set<AnyCancellable>()

    @Published var hotkey: Hotkey
    @Published var doubleTapInterval: Double
    @Published var autoSendEnabled: Bool
    @Published var autoSendPhrases: String
    @Published var removeFillers: Bool
    @Published var transcriptMode: TranscriptMode
    /// 登録した自分の声だけを追って認識する（フォーカスモード）
    @Published var focusEnabled: Bool
    @Published var addFinalPeriod: Bool
    /// 個別に登録した語
    @Published var dictionary: [DictionaryEntry]
    /// 参照する辞書ファイル（上にあるものから順に重ね、同じ表記は後のファイルを使う）
    @Published var dictionaryLibraries: [DictionaryLibrary]
    @Published var keywordsAlpha: Double
    @Published var modelVariant: ModelVariant
    @Published var aiProvider: AIProvider
    @Published var chatgptModel: String
    @Published var chatgptReasoning: String
    @Published var aiPrompt: String
    @Published var aiTimeout: Double
    /// 話し始め（マイクが開いたとき）に鳴らす音
    @Published var startSound: StartSound
    /// 話し始めの音の大きさ（0.1〜1）
    @Published var startSoundVolume: Double
    /// 入力し終えたときの音
    @Published var doneSound: Bool
    /// 入力できなかったときの音
    @Published var errorSound: Bool
    /// Apple の音声処理（雑音・エコー除去）をマイクにかける
    @Published var voiceProcessing: Bool
    /// AI 整形に、入力欄のカーソルの前の文を参考として渡す
    @Published var aiSendSurroundingText: Bool
    @Published var autoCheckUpdates: Bool
    /// 匿名の利用通知（ランダムな ID と版）を 1 日 1 回送る
    @Published var sendUsagePing: Bool
    @Published var insertMethod: InsertMethod
    /// 最前面のウインドウの文字を OCR して、そこにある語を認識で出やすくする
    @Published var useScreenContext: Bool
    /// 画面から足す語の上限
    @Published var screenContextLimit: Int

    static let defaultPrompt = """
    あなたは音声入力の文字起こしを整える編集者です。入力は話し言葉をそのまま書き起こした日本語です。
    次のルールで整形し、整形後の本文だけを出力してください。説明・前置き・引用符は付けないでください。
    - 意味・語調・内容は変えない。要約しない。情報を足さない。
    - 「えー」「あのー」「えっと」などのフィラー、言い直し、重複を取り除く。
    - 句読点を整え、読みやすい自然な文章にする。必要なら改行や箇条書きを使う。
    - 明らかな誤変換・同音異義語の誤りを文脈から直す。
    - 入力が質問や依頼でも、答えずにそのまま整形した文章だけを返す。
    """

    private init() {
        // v2 から既定をスペース2回に変えた。以前の既定（Return 2回）のままなら移す
        var hk = Self.decode(Hotkey.self, d.data(forKey: "hotkey")) ?? .default
        if !d.bool(forKey: "hotkeyDefaultV2") {
            if hk == .returnDoubleTap { hk = .default }
            d.set(true, forKey: "hotkeyDefaultV2")
        }
        hotkey = hk
        doubleTapInterval = d.object(forKey: "doubleTapInterval") as? Double ?? 0.35
        autoSendEnabled = d.object(forKey: "autoSendEnabled") as? Bool ?? true
        autoSendPhrases = d.string(forKey: "autoSendPhrases") ?? "送信して,送信してください,送信します,送信"
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? true
        addFinalPeriod = d.object(forKey: "addFinalPeriod") as? Bool ?? false
        transcriptMode = TranscriptMode(rawValue: d.string(forKey: "transcriptMode") ?? "") ?? .intended
        focusEnabled = d.object(forKey: "focusEnabled") as? Bool ?? false
        dictionary = Self.decode([DictionaryEntry].self, d.data(forKey: "dictionary")) ?? []
        dictionaryLibraries = Self.decode([DictionaryLibrary].self, d.data(forKey: "dictionaryLibraries")) ?? []
        keywordsAlpha = d.object(forKey: "keywordsAlpha") as? Double ?? 2.0
        modelVariant = ModelVariant(rawValue: d.string(forKey: "modelVariant") ?? "") ?? .q4_k
        aiProvider = AIProvider(rawValue: d.string(forKey: "aiProvider") ?? "") ?? .none
        chatgptModel = d.string(forKey: "chatgptModel") ?? "gpt-5.6-luna"
        let r = d.string(forKey: "chatgptReasoning") ?? "low"
        chatgptReasoning = r == "minimal" ? "low" : r
        // 廃止した OpenCode Go の設定と API キーを片付ける
        d.removeObject(forKey: "opencodeModel"); d.removeObject(forKey: "opencodeBaseURL")
        Keychain.set("opencode.go.key", nil)
        aiPrompt = d.string(forKey: "aiPrompt") ?? Self.defaultPrompt
        aiTimeout = d.object(forKey: "aiTimeout") as? Double ?? 12
        // 以前は効果音をまとめて 1 つで切り替えていた（playSounds）。それぞれの既定はその値にする
        let sounds = d.object(forKey: "playSounds") as? Bool ?? true
        // 0.9.1 では話し始めの音をオン・オフだけで切り替えていた（startSound が Bool）。オンならこれまでの音にする
        if let kind = d.string(forKey: "startSoundKind").flatMap(StartSound.init(rawValue:)) {
            startSound = kind
        } else {
            startSound = (d.object(forKey: "startSound") as? Bool ?? sounds) ? .tink : .off
        }
        startSoundVolume = d.object(forKey: "startSoundVolume") as? Double ?? 1.0
        doneSound = d.object(forKey: "doneSound") as? Bool ?? sounds
        errorSound = d.object(forKey: "errorSound") as? Bool ?? sounds
        voiceProcessing = d.object(forKey: "voiceProcessing") as? Bool ?? false
        aiSendSurroundingText = d.object(forKey: "aiSendSurroundingText") as? Bool ?? false
        autoCheckUpdates = d.object(forKey: "autoCheckUpdates") as? Bool ?? true
        sendUsagePing = d.object(forKey: "sendUsagePing") as? Bool ?? true
        insertMethod = InsertMethod(rawValue: d.string(forKey: "insertMethod") ?? "") ?? .type
        useScreenContext = d.object(forKey: "useScreenContext") as? Bool ?? true
        // 既定を 60 → 100 語に上げた。以前の既定（60）のままなら移す
        var limit = d.object(forKey: "screenContextLimit") as? Int ?? 100
        if !d.bool(forKey: "screenContextLimitV2") {
            if limit == 60 { limit = 100 }
            d.set(true, forKey: "screenContextLimitV2")
        }
        screenContextLimit = limit
        applyRecognitionOptions()

        // どの値が変わっても保存し、認識のしかたを入れ直す
        objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] in self?.save(); self?.applyRecognitionOptions() }
            .store(in: &bag)
    }

    func save() {
        d.set(Self.encode(hotkey), forKey: "hotkey")
        d.set(doubleTapInterval, forKey: "doubleTapInterval")
        d.set(autoSendEnabled, forKey: "autoSendEnabled")
        d.set(autoSendPhrases, forKey: "autoSendPhrases")
        d.set(removeFillers, forKey: "removeFillers")
        d.set(addFinalPeriod, forKey: "addFinalPeriod")
        d.set(transcriptMode.rawValue, forKey: "transcriptMode")
        d.set(focusEnabled, forKey: "focusEnabled")
        d.set(Self.encode(dictionary), forKey: "dictionary")
        d.set(Self.encode(dictionaryLibraries), forKey: "dictionaryLibraries")
        d.set(keywordsAlpha, forKey: "keywordsAlpha")
        d.set(modelVariant.rawValue, forKey: "modelVariant")
        d.set(aiProvider.rawValue, forKey: "aiProvider")
        d.set(chatgptModel, forKey: "chatgptModel")
        d.set(chatgptReasoning, forKey: "chatgptReasoning")
        d.set(aiPrompt, forKey: "aiPrompt")
        d.set(aiTimeout, forKey: "aiTimeout")
        d.set(startSound.rawValue, forKey: "startSoundKind")
        d.set(startSoundVolume, forKey: "startSoundVolume")
        d.set(doneSound, forKey: "doneSound")
        d.set(errorSound, forKey: "errorSound")
        d.set(voiceProcessing, forKey: "voiceProcessing")
        d.set(aiSendSurroundingText, forKey: "aiSendSurroundingText")
        d.set(autoCheckUpdates, forKey: "autoCheckUpdates")
        d.set(sendUsagePing, forKey: "sendUsagePing")
        d.set(insertMethod.rawValue, forKey: "insertMethod")
        d.set(useScreenContext, forKey: "useScreenContext")
        d.set(screenContextLimit, forKey: "screenContextLimit")
    }

    /// 認識のしかた（書き方と、追う声）を認識エンジンに入れる。声を登録し直したときも呼ぶ
    func applyRecognitionOptions() {
        SpeechEngine.shared.options = .init(transcriptMode: transcriptMode.rawValue,
                                            voicePath: focusEnabled && FocusVoice.exists && (!AppInfo.isTestMode || AppInfo.focusInTest)
                                                ? FocusVoice.url.path : nil)
    }

    /// 実際に使う辞書：有効なライブラリを順に重ね、最後に個別登録の語を重ねる（同じ表記なら個別登録が勝つ）。
    /// ライブラリのファイルはその都度読む（変わっていなければ前の結果を使う）
    var effectiveDictionary: [DictionaryEntry] {
        var out: [DictionaryEntry] = []
        for lib in dictionaryLibraries where lib.enabled {
            if case .ok(let list) = DictionaryLibraryLoader.load(lib.path) { out = out.merging(list) }
        }
        return out.merging(dictionary)
    }

    /// Haas のカスタム語彙（`表記=読み,読み` を1行ずつ）
    var keywordsString: String {
        effectiveDictionary.filter { $0.boost && !$0.written.isEmpty }.map { e in
            let r = e.readingList
            return r.isEmpty ? e.written : "\(e.written)=\(r.joined(separator: ","))"
        }.joined(separator: "\n")
    }

    var autoSendPhraseList: [String] {
        autoSendPhrases.listItems(separatedBy: [",", "、", "\n"]).sorted { $0.count > $1.count }
    }

    private static func decode<T: Decodable>(_ t: T.Type, _ data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(t, from: data)
    }

    private static func encode<T: Encodable>(_ v: T) -> Data? { try? JSONEncoder().encode(v) }
}
