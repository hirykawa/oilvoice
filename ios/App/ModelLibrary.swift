import SwiftUI

@MainActor
final class ModelLibrary: ObservableObject {
    static let shared = ModelLibrary()
    @Published private(set) var installed = CoreMLModel.isInstalled
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var progress: Double?
    @Published private(set) var error: String?
    private var job: Task<Void, Never>?
    private var generation = UUID()

    func download() {
        guard !busy else { return }
        busy = true
        status = "ダウンロード中"
        progress = 0
        error = nil
        let token = UUID()
        generation = token
        job = Task {
            let previous = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer {
                UIApplication.shared.isIdleTimerDisabled = previous
                installed = CoreMLModel.isInstalled
                busy = false
                job = nil
            }
            do {
                try await CoreMLModel.install { title, value in
                    Task { @MainActor in
                        guard self.generation == token, self.busy, self.job?.isCancelled == false else { return }
                        self.status = title
                        self.progress = value
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? AppError)?.message ?? "モデルを準備できません。空き容量と通信環境を確認して、もう一度お試しください。"
                }
            }
        }
    }

    func cancel() {
        status = "中止しています"
        progress = nil
        job?.cancel()
    }

    func remove() {
        guard !busy else { return }
        error = nil
        do { try CoreMLModel.remove() }
        catch { self.error = "モデルを削除できませんでした。もう一度お試しください。" }
        installed = CoreMLModel.isInstalled
    }
}

struct ModelDownload: View {
    @ObservedObject private var library = ModelLibrary.shared

    var body: some View {
        if library.busy {
            VStack(alignment: .leading, spacing: 10) {
                if let value = library.progress {
                    ProgressView(value: value) { Text(library.status) }
                        currentValueLabel: { Text(value, format: .percent.precision(.fractionLength(0))) }
                } else {
                    ProgressView(library.status)
                }
                Text("この画面を開いたままお待ちください。").font(.footnote).foregroundStyle(.secondary)
                Button("中止", role: .cancel) { library.cancel() }.accessibilityIdentifier("cancelDownload")
            }
        } else if !library.installed {
            VStack(alignment: .leading, spacing: 10) {
                Text("日本語音声認識モデル").font(.headline)
                Text("初回に約670 MBをダウンロードします。Wi-Fiの利用をおすすめします。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("取得") { library.download() }
                    .buttonStyle(.borderedProminent).tint(Theme.amber).foregroundStyle(Theme.ink)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let error = library.error {
            Text(error).font(.callout).foregroundStyle(.red)
        }
    }
}

struct ModelLibraryView: View {
    @ObservedObject private var library = ModelLibrary.shared
    @State private var usage: (speech: Int64, speaker: Int64)?
    @State private var speakerError: String?
    @State private var action: Action?
    private enum Action: String, Identifiable {
        case repair = "日本語音声認識モデルを再取得"
        case delete = "日本語音声認識モデルを削除"
        case speaker = "声の登録用モデルを削除"
        var id: String { rawValue }
        var detail: String {
            switch self {
            case .repair: return "約670 MBを再取得します。変換が終わるまで現在のモデルを残すため、追加の空き容量が必要です。"
            case .delete: return "再取得するまで音声入力と文字起こしは使えません。手入力、辞書、登録した声は残ります。"
            case .speaker: return "登録した声は残ります。声を登録し直すときに約51 MBを再取得します。"
            }
        }
    }
    private func size(_ bytes: Int64?) -> String {
        bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "確認中…"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("使用容量", value: size(usage?.speech))
                ModelDownload()
                if !library.busy {
                    if library.installed {
                        Button("再取得") { action = .repair }
                    }
                    if library.installed || (usage?.speech ?? 0) > 0 {
                        Button("音声認識モデルを削除", role: .destructive) { action = .delete }
                    }
                }
            } header: { Text("日本語音声認識モデル") } footer: {
                Text("Haas（Core ML）を使います。認識に繰り返し失敗するときは、再取得をお試しください。")
            }
            Section {
                LabeledContent("使用容量", value: size(usage?.speaker))
                if SpeakerModel.ready {
                    Button("登録用モデルを削除", role: .destructive) { action = .speaker }
                }
                if let speakerError { Text(speakerError).foregroundStyle(.red) }
            } header: { Text("声の登録用モデル") } footer: {
                Text("フォーカスモードで声を登録するときに使います。登録した声は「フォーカスモード」で削除できます。")
            }
        }
        .navigationTitle("モデル管理")
        .task(id: library.busy) { if !library.busy { usage = await CoreMLModel.storage() } }
        .alert(item: $action) { item in
            let run = {
                switch item {
                case .repair: library.download()
                case .delete: library.remove()
                case .speaker:
                    do { try FileManager.default.removeItem(at: SpeakerModel.compiled); speakerError = nil }
                    catch { speakerError = "登録用モデルを削除できませんでした。" }
                }
                Task { usage = await CoreMLModel.storage() }
            }
            return Alert(title: Text(item.rawValue), message: Text(item.detail),
                         primaryButton: item == .repair ? .default(Text("再取得"), action: run) : .destructive(Text("削除"), action: run),
                         secondaryButton: .cancel(Text("キャンセル")))
        }
    }
}
