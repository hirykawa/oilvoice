import AVFoundation
import SwiftUI

struct HomeView: View {
    @ObservedObject private var session = DictationSession.shared
    @ObservedObject private var models = ModelManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var setup = SetupStatus()
    @State private var trial = ""

    private var modelReady: Bool { models.isReady(settings.engine) }

    var body: some View {
        NavigationStack {
            List {
                Section { DictationCard(session: session) { trial = trial + $0 } }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if !(modelReady && setup.complete) { setupSection }
                Section {
                    TextField("ここをタップして、キーボードを試す", text: $trial, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("trial")
                } header: { Text("試す") } footer: {
                    Text("🌐 を長押しして OilVoice を選び、「話す」を押します。")
                }
                Section {
                    NavigationLink { DictionaryView() } label: { row("辞書", "character.book.closed", "\(settings.dictionary.count) 語") }
                    NavigationLink { SettingsView() } label: { row("設定", "gearshape", "") }
                }
            }
            .navigationTitle("OilVoice")
        }
        .sheet(isPresented: $session.openedFromKeyboard) { ReturnGuide(session: session) }
        .onChange(of: scenePhase, initial: true) { _, p in 
            if p == .active { setup = SetupStatus(); session.warmUp() }
            if p == .background { session.release() }
        }
    }

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        LabeledContent { Text(value) } label: { Label(title, systemImage: icon).foregroundStyle(.primary) }
    }

    // MARK: - 準備

    private var setupSection: some View {
        Section("使う準備") {
            SetupRow(done: modelReady, title: "認識モデルをダウンロード", detail: modelDetail) {
                if case .downloading(_, let p) = models.state { ProgressView(value: p).frame(width: 60) }
                else if case .verifying = models.state { ProgressView() }
                else { Button("取得", action: download) }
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
                                            : "同じ画面でオンにする。アプリと文字を受け渡すのに使います") {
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
        default: return "\(settings.engine.size)。Wi-Fi をおすすめします"
        }
    }

    private func download() {
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await models.ensure(settings.engine)
                session.warmUp()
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

/// アプリの中でも話せる、大きなボタン
private struct DictationCard: View {
    @ObservedObject var session: DictationSession
    /// 文字を「試す」欄に入れる
    let insert: (String) -> Void
    private var s: LinkState { session.state }
    private var listening: Bool { s.phase == .listening }

    var body: some View {
        VStack(spacing: 16) {
            Button {
                if listening { session.finish() } else { Task { await session.start() } }
            } label: {
                Circle().fill(Theme.amber.gradient).frame(width: 112, height: 112)
                    .overlay { Waveform(level: listening ? s.level : 0.6).frame(width: 60, height: 58) }
                    .scaleEffect(listening ? 1 + CGFloat(s.level) * 0.08 : 1)
            }
            .buttonStyle(.plain)
            .disabled(s.phase == .finishing)
            .accessibilityLabel(listening ? "話し終える" : "話す")
            .accessibilityValue(ModelManager.shared.isReady(AppSettings.shared.engine) ? (session.preparing ? "準備しています" : "") : "認識モデルがありません")
            .accessibilityIdentifier("talk")

            message.multilineTextAlignment(.center).frame(maxWidth: .infinity)
            if let r = s.result {
                HStack {
                    Button("コピー", systemImage: "doc.on.doc") { UIPasteboard.general.string = r.text }
                    Button("下の欄に入れる", systemImage: "arrow.down") { insert(r.text) }
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            if s.phase == .ready {
                Button("待機を終える（マイクを閉じる）") { session.end() }.font(.footnote)
            }
        }
        .padding(.vertical, 20).padding(.horizontal, 16)
    }

    private var message: Text {
        if session.preparing, s.phase == .off { return Text("認識モデルを準備しています…（初回は 1〜2 分）").foregroundStyle(.secondary) }
        if let e = s.error { return Text(e).foregroundStyle(.red) }
        switch s.phase {
        case .off: return Text("タップして話す").foregroundStyle(.secondary)
        case .ready: return s.result.map { Text($0.text) } ?? Text("待機中。キーボードからすぐに話せます").foregroundStyle(.secondary)
        case .listening where s.fixed.isEmpty && s.partial.isEmpty: return Text("話してください").foregroundStyle(.secondary)
        case .listening: return Text("\(Text(s.fixed))\(Text(s.partial).foregroundStyle(.secondary))")
        case .finishing: return Text("文字にしています…").foregroundStyle(.secondary)
        }
    }
}

/// キーボードから開かれたときの案内。iOS には元のアプリへ自動で戻る公開の方法がないので、手で戻ってもらう
private struct ReturnGuide: View {
    @ObservedObject var session: DictationSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Waveform(level: session.state.level, color: Theme.amber).frame(width: 110, height: 100)
            if let e = session.state.error {
                Text(e).foregroundStyle(.red).multilineTextAlignment(.center)
            } else {
                Text("聞いています").font(.title.bold())
                Text("そのまま話しながら、元のアプリに戻ってください。\n話し終えたら、キーボードの「入力」を押します。")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            Spacer()
            if session.state.error == nil {
                VStack(spacing: 10) {
                    swipeHint
                    Text("左上の「◀」をタップ、または\n画面のいちばん下を右へスワイプ").font(.headline).multilineTextAlignment(.center)
                    Text("待機中は、次から切り替えずに話せます").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .presentationDetents([.large])
        .accessibilityIdentifier("returnGuide")
    }

    private var swipeHint: some View {
        Image(systemName: "arrow.right").font(.system(size: 34, weight: .semibold)).foregroundStyle(Theme.amber)
            .phaseAnimator([false, true]) { v, on in
                v.offset(x: reduceMotion ? 0 : (on ? 44 : -44)).opacity(reduceMotion || !on ? 1 : 0.2)
            } animation: { _ in .easeInOut(duration: 0.9) }
            .accessibilityHidden(true)
    }
}
