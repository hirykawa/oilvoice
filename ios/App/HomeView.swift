import AVFoundation
import SwiftUI

struct HomeView: View {
    @ObservedObject private var models = ModelManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var setup = SetupStatus()
    @State private var trial = ""

    private var modelReady: Bool { models.isReady }

    var body: some View {
        NavigationStack {
            List {
                if modelReady {
                    Section {
                        HStack(spacing: 14) {
                            Waveform(level: 0.85).frame(width: 30, height: 28)
                                .padding(10).background(Theme.amber.gradient, in: .rect(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Haas（Core ML）").font(.headline)
                                Text("モデル取得済み").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !(modelReady && setup.complete) { setupSection }
                Section {
                    TextField("ここをタップして、キーボードを試す", text: $trial, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("trial")
                } header: { Text("試す") } footer: {
                    Text("🌐 を長押しして OilVoice を選び、「話す」を押します。話し終えたら「入力」を押してください。ほかのアプリでも同じ手順で使えます。")
                }
                Section {
                    NavigationLink { DictionaryView() } label: { row("辞書", "character.book.closed", "\(settings.dictionary.count) 語") }
                    NavigationLink { SettingsView() } label: { row("設定", "gearshape", "") }
                }
            }
            .navigationTitle("OilVoice")
        }
        .onChange(of: scenePhase, initial: true) { _, p in
            if p == .active {
                setup = SetupStatus()
                DictionarySync.shared.refresh()
            }
        }
    }

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        LabeledContent { Text(value) } label: { Label(title, systemImage: icon).foregroundStyle(.primary) }
    }

    // MARK: - 準備

    private var setupSection: some View {
        Section("使う準備") {
            if !modelReady {
                SetupRow(done: false, title: "Haas（Core ML）をダウンロード", detail: modelDetail) {
                    if case .downloading(_, let p) = models.state { ProgressView(value: p).frame(width: 60) }
                    else if case .verifying = models.state { ProgressView() }
                    else { Button("取得", action: download) }
                }
            }
            SetupRow(done: setup.microphone == .granted, title: "マイクを許可",
                     detail: "音声は iPhone の中だけで処理し、残しません") {
                Button("許可") {
                    if setup.microphone == .denied { openSettings(); return }
                    Task { _ = await AVAudioApplication.requestRecordPermission(); setup = SetupStatus() }
                }
            }
            SetupRow(done: setup.keyboard, title: "キーボードを追加",
                     detail: "設定 › キーボード で OilVoice をオンにする") { Button("設定", action: openSettings) }
            SetupRow(done: setup.fullAccess, title: "フルアクセスを許可",
                     detail: setup.keyboard ? "オンにしたあと、下の「試す」で一度 OilVoice に切り替えると確認できます"
                                            : "同じ画面でオンにする。モデルや辞書を共有するために必要です") {
                Button("設定", action: openSettings)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var modelDetail: String {
        switch models.state {
        case .downloading(let what, let p): return "\(what) \(Int(p * 100))%（この画面のまま待ってください）"
        case .verifying: return "確認しています…"
        case .failed(let m): return m
        default: return "約 0.67 GB。Wi-Fi をおすすめします"
        }
    }

    private func download() {
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await models.ensure()
            } catch { await MainActor.run { models.state = .failed(error.localizedDescription) } }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func openSettings() { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
}

/// 使う準備がどこまでできているか
struct SetupStatus {
    let microphone = AVAudioApplication.shared.recordPermission
    /// 追加したキーボードの一覧から調べる
    let keyboard = (UserDefaults.standard.array(forKey: "AppleKeyboards") as? [String])?.contains(AppInfo.keyboardBundleID) ?? false
    let fullAccess = Link.defaults?.bool(forKey: Link.fullAccessKey) ?? false
    var complete: Bool { microphone == .granted && keyboard && fullAccess }
}

private struct SetupRow<Action: View>: View {
    let done: Bool
    let title: String
    let detail: String
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(done ? Theme.amber : .secondary)
                .accessibilityLabel(done ? "済み" : "まだ")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !done { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if !done { action }
        }
    }
}
