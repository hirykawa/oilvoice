import Combine
import Foundation

/// iOS 版の設定。共有しているコード（LiveTranscriber・TextFormatter）が読む名前は Mac 版にそろえる
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard
    private var bag = Set<AnyCancellable>()

    @Published var removeFillers: Bool
    @Published var addFinalPeriod: Bool
    @Published var transcriptMode: TranscriptMode
    @Published var dictionary: [DictionaryEntry]
    @Published var engine: EngineKind
    /// 最後に使ってから、マイクを開いたまま待つ分数
    @Published var standbyMinutes: Int

    static let standbyChoices = [1, 5, 15, 30, 60]
    let modelVariant = ModelVariant.q4_k
    let keywordsAlpha = 2.0
    // iOS のキーボードは送信ボタンを押せないので、「送信して」は使わない
    let autoSendEnabled = false
    let autoSendPhraseList: [String] = []

    var effectiveDictionary: [DictionaryEntry] { dictionary }

    private init() {
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? true
        addFinalPeriod = d.object(forKey: "addFinalPeriod") as? Bool ?? false
        transcriptMode = TranscriptMode(rawValue: d.string(forKey: "transcriptMode") ?? "") ?? .intended
        dictionary = d.data(forKey: "dictionary").flatMap { try? JSONDecoder().decode([DictionaryEntry].self, from: $0) } ?? []
        engine = EngineKind(rawValue: d.string(forKey: "engine") ?? "") ?? .coreML
        standbyMinutes = d.object(forKey: "standbyMinutes") as? Int ?? 5
        apply()
        objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] in self?.save(); self?.apply() }
            .store(in: &bag)
    }

    private func save() {
        d.set(removeFillers, forKey: "removeFillers")
        d.set(addFinalPeriod, forKey: "addFinalPeriod")
        d.set(transcriptMode.rawValue, forKey: "transcriptMode")
        d.set(try? JSONEncoder().encode(dictionary), forKey: "dictionary")
        d.set(engine.rawValue, forKey: "engine")
        d.set(standbyMinutes, forKey: "standbyMinutes")
    }

    private func apply() {
        SpeechEngine.shared.options = .init(transcriptMode: transcriptMode.rawValue)
    }
}
