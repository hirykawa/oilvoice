import SwiftUI
import UniformTypeIdentifiers

/// iOS の共有メニューと「ファイル」のどちらからも、選ばれた 1 件だけを読む。
final class MemoRequest: ObservableObject, Identifiable {
    @Published private(set) var url: URL?
    private var scoped = false

    init(url: URL? = nil) { if let url { select(url) } }

    func select(_ file: URL) {
        guard url != file else { return }
        close()
        scoped = file.startAccessingSecurityScopedResource()
        url = file
    }

    deinit { close() }

    func close() {
        guard let url else { return }
        self.url = nil
        if scoped { url.stopAccessingSecurityScopedResource() }
        // 共有時に iOS が本体の Inbox に作ったコピーだけが対象。「ファイル」の原本には触れない。
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        if url.deletingLastPathComponent().resolvingSymlinksInPath().path == inbox.resolvingSymlinksInPath().path {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

struct MemoView: View {
    @ObservedObject var request: MemoRequest
    @ObservedObject private var library = ModelLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var focus = false
    @State private var voice = try? FocusVoice.read()
    @State private var task: Task<Void, Never>?
    @State private var status = ""
    @State private var progress = 0.0
    @State private var transcript = ""
    @State private var copied = false
    @State private var confirmClose = false
    private var needsConfirmation: Bool { !transcript.isEmpty && !copied }
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let url = request.url {
                        Label(url.lastPathComponent, systemImage: "waveform")
                            .font(.headline).lineLimit(2)
                    }
                    if task == nil && transcript.isEmpty {
                        Button { picking = true } label: {
                            Label(request.url == nil ? "ファイルから選ぶ" : "別の録音を選ぶ", systemImage: "folder")
                        }
                        .accessibilityIdentifier("pickMemo")
                        if voice != nil {
                            Toggle("この録音で自分の声を優先", isOn: $focus)
                        }
                    }
                } header: { Text("録音") } footer: {
                    if request.url == nil {
                        Text("ボイスメモで録音の「…」から「共有」を押し、OilVoice を選ぶと直接開けます。表示されないときは「ファイルに保存」してからここで選んでください。")
                    } else if task == nil && transcript.isEmpty {
                        Text("録音はこの iPhone で処理します。辞書と書き方の設定を使います。")
                    }
                }

                if !library.installed || library.busy {
                    Section { ModelDownload() }
                } else if request.url != nil {
                    Section {
                        if task != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                ProgressView(value: progress).tint(Theme.amber)
                                Text(status).font(.footnote).monospacedDigit()
                            }
                            Button("中止", role: .cancel) { task?.cancel() }
                        } else if transcript.isEmpty {
                            Button(action: start) {
                                Label("文字起こしを開始", systemImage: "text.bubble.fill")
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                            .listRowBackground(Theme.amber)
                            .foregroundStyle(Theme.ink)
                            .accessibilityIdentifier("startMemo")
                        } else {
                            Label(status, systemImage: progress == 1 ? "checkmark.circle" : "pause.circle")
                            Button {
                                UIPasteboard.general.string = transcript
                                copied = true
                            } label: { Label(copied ? "コピーしました" : "全文をコピー", systemImage: "doc.on.doc") }
                            ShareLink(item: transcript) { Label("テキストを共有", systemImage: "square.and.arrow.up") }
                        }
                    } footer: {
                        if task != nil { Text("完了までこの画面を開いておいてください。") }
                        else if !transcript.isEmpty { Text("閉じると結果は消えます。必要な場合はコピーまたは共有してください。") }
                    }
                }
                if let message { Text(message).font(.callout).foregroundStyle(.red) }
                if !transcript.isEmpty {
                    Section("文字起こし") {
                        Text(transcript).textSelection(.enabled).lineSpacing(5)
                            .accessibilityIdentifier("memoTranscript")
                    }
                }
            }
            .navigationTitle("ボイスメモを文字起こし")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") {
                        if needsConfirmation { confirmClose = true } else { dismiss() }
                    }.disabled(task != nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
                do { request.select(try result.get()); message = nil }
                catch { message = "録音を開けませんでした。もう一度選んでください。" }
            }
        }
        .tint(.primary)
        .interactiveDismissDisabled(task != nil || needsConfirmation)
        .alert("文字起こしを閉じますか？", isPresented: $confirmClose) {
            Button("コピーして閉じる") { UIPasteboard.general.string = transcript; dismiss() }
            Button("結果を破棄", role: .destructive) { dismiss() }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("閉じると、この画面の文字は消えます。元の録音は残ります。") }
        .onDisappear { task?.cancel() }
    }

    private func start() {
        guard task == nil, let url = request.url else { return }
        let prefs = AppSettings.shared.preferences
        let embedding = focus ? voice?.embedding : nil
        status = "音声認識モデルを準備しています…"
        progress = 0
        message = nil
        task = Task {
            let disabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer {
                UIApplication.shared.isIdleTimerDisabled = disabled
                task = nil
            }
            do {
                let result = try await MemoTranscriber.run(url: url, settings: prefs, voice: embedding) { elapsed, total, added in
                    progress = min(0.99, elapsed / total)
                    status = "文字起こし中　\(clock(elapsed)) / \(clock(total))"
                    if !added.isEmpty { transcript += added }
                }
                try Task.checkCancellation()
                transcript = result
                progress = 1
                status = "文字起こしが完了しました"
            } catch {
                status = "途中までの文字起こし"
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func clock(_ value: Double) -> String {
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
