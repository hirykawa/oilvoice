import AVFoundation
import SwiftUI

struct HomeView: View {
    @ObservedObject private var models = ModelLibrary.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var confirmed = Link.defaults?.bool(forKey: Link.fullAccessKey) ?? false
    @State private var showGuide = false
    @State private var trial = ""
    @State private var memo: MemoRequest?
    @State private var busyNotice = false

    private var needsGuide: Bool { !confirmed || microphone != .granted }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if models.installed && !models.busy {
                        Label("モデル取得済み", systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if !models.installed {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("話した日本語を文字に", systemImage: "waveform")
                                .font(.title2.bold())
                            Text("キーボードでの音声入力と、録音ファイルの文字起こしができます。音声はこのiPhoneで処理します。")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                    ModelDownload()
                }
                Section {
                    Button { memo = MemoRequest() } label: {
                        Label("ボイスメモを文字起こし", systemImage: "waveform.badge.magnifyingglass")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("openMemo")
                } footer: {
                    Text("録音ファイルの文字起こしには、マイクもキーボードの設定も不要です。")
                }
                Section {
                    if needsGuide {
                        setupSteps
                    } else {
                        DisclosureGroup("キーボードの設定方法", isExpanded: $showGuide) { setupSteps }
                    }
                    TextField("ここをタップして試す", text: $trial, axis: .vertical)
                        .lineLimit(2...8)
                        .accessibilityIdentifier("trial")
                } header: { Text("キーボードで入力") } footer: {
                    Text("地球儀キーを長押しして OilVoice を選びます。音声入力では「話す」を押し、話し終えたら「入力」を押してください。")
                }
                Section {
                    NavigationLink { DictionaryView() } label: { row("辞書", "character.book.closed", "\(settings.dictionary.count) 語") }
                    NavigationLink { SettingsView() } label: { row("設定", "gearshape", "") }
                }
            }
            .navigationTitle("OilVoice")
        }
        .sheet(item: Binding(get: { memo }, set: { next in
            if next == nil { memo?.close() }
            memo = next
        })) { request in
            MemoView(request: request)
                .alert("先に開いた録音を閉じてから、もう一度共有してください。", isPresented: $busyNotice) {}
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            if let memo {
                if url == memo.url { return }
                if memo.url == nil { memo.select(url); return }
                MemoRequest(url: url).close()
                busyNotice = true
                return
            }
            memo = MemoRequest(url: url)
        }
        .onChange(of: scenePhase, initial: true) { _, p in
            if p == .active {
                microphone = AVAudioApplication.shared.recordPermission
                confirmed = Link.defaults?.bool(forKey: Link.fullAccessKey) ?? false
                DictionarySync.shared.refresh()
            }
        }
    }

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        LabeledContent { Text(value) } label: { Label(title, systemImage: icon).foregroundStyle(.primary) }
    }

    // MARK: - 準備

    @ViewBuilder private var setupSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("1. キーボードを追加").font(.headline)
            Text("設定の「キーボード」で OilVoice をオンにします。手入力はこれだけで使えます。")
            Text("2. 音声入力を使う場合").font(.headline)
            Text("マイクと「フルアクセスを許可」をオンにします。フルアクセスはモデル・辞書・声紋・設定の共有と、処理時間の記録に使います。音声や入力内容を開発者には送りません。")
            if microphone != .granted {
                Button(microphone == .denied ? "マイクの設定を開く" : "マイクを許可") {
                    if microphone == .denied { openSettings(); return }
                    Task {
                        _ = await AVAudioApplication.requestRecordPermission()
                        microphone = AVAudioApplication.shared.recordPermission
                    }
                }.buttonStyle(.bordered)
            }
            Button("キーボード設定を開く", action: openSettings).buttonStyle(.bordered)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func openSettings() {
        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
    }
}
