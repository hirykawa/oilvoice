import Combine
import Foundation

/// 辞書と書き方を保存し、キーボードにも渡す。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard
    private var bag = Set<AnyCancellable>()

    @Published var removeFillers: Bool
    @Published var addFinalPeriod: Bool
    @Published var transcriptMode: TranscriptMode
    @Published var dictionary: [DictionaryEntry]

    private init() {
        removeFillers = d.object(forKey: "removeFillers") as? Bool ?? false
        addFinalPeriod = d.object(forKey: "addFinalPeriod") as? Bool ?? false
        transcriptMode = TranscriptMode(rawValue: d.string(forKey: "transcriptMode") ?? "") ?? .intended
        dictionary = d.data(forKey: "dictionary").flatMap { try? JSONDecoder().decode([DictionaryEntry].self, from: $0) } ?? []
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
    }

    var preferences: KeyboardPreferences {
        KeyboardPreferences(effectiveDictionary: dictionary, transcriptMode: transcriptMode,
                            removeFillers: transcriptMode == .intended || removeFillers,
                            addFinalPeriod: addFinalPeriod)
    }

    private func apply() { preferences.save() }
}
