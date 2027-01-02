import SwiftUI
import AVFoundation

struct FocusView: View {
    @StateObject private var enrollment = VoiceEnrollment()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                Toggle("自分の声を優先", isOn: Binding(
                    get: { enrollment.voice?.enabled == true }, set: enrollment.setEnabled))
                    .accessibilityIdentifier("focusToggle")
                    .disabled(enrollment.voice == nil || enrollment.phase != .idle)
                if let voice = enrollment.voice {
                    LabeledContent("登録済み", value: voice.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline)
                }
            } footer: {
                Text("登録後は次の音声入力からキーボードで自分の声を優先します。周りの声を完全に除けるわけではありません。")
            }

            Section {
                if enrollment.ready {
                    Text("今日はいい天気ですね。午前中に資料をまとめて、お昼から打ち合わせがあります。終わったら、結果をメールで送っておきます。")
                        .lineSpacing(4)
                }
                switch enrollment.phase {
                case .idle:
                    Button(action: enrollment.start) {
                        if !enrollment.ready {
                            Label("登録用モデルを取得（約51 MB）", systemImage: "arrow.down.circle")
                        } else {
                            Label(enrollment.voice == nil ? "録音を開始" : "録音して登録し直す", systemImage: "mic.fill")
                        }
                    }
                    .accessibilityIdentifier(enrollment.ready ? "focusRecord" : "focusDownload")
                    .tint(.primary)
                case .recording:
                    HStack {
                        Waveform(level: enrollment.level, color: Theme.amber).frame(width: 38, height: 28)
                        Text("録音中").foregroundStyle(.red)
                        Spacer()
                        Text("\(Int(enrollment.seconds)) / 15 秒").monospacedDigit()
                    }
                    Button("読み終えたら登録", action: enrollment.finish)
                        .tint(.primary)
                        .disabled(enrollment.seconds < 5)
                        .accessibilityIdentifier("focusFinish")
                case .requesting: ProgressView("マイクを準備しています…")
                case .downloading: ProgressView("登録用モデルを取得・変換しています…")
                case .processing: ProgressView("この iPhone で声紋を作成しています…")
                }
                if enrollment.phase != .idle {
                    Button("キャンセル", role: .cancel, action: enrollment.cancel)
                }
                if let message = enrollment.message {
                    Text(message).foregroundStyle(.red).font(.callout)
                    if enrollment.denied {
                        Button("マイクの設定を開く") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    }
                }
            } header: {
                Text(enrollment.ready ? "静かな場所で、普段の声で読み上げてください" : "自分の声を登録")
            } footer: {
                Text(enrollment.ready
                     ? "録音は5秒以上、最長15秒です。読み終えたら登録してください。登録に成功すると自動でオンになります。"
                     : "初回のみ必要です。取得後に「録音を開始」を押すまでマイクは使いません。")
            }
            Section {
                if enrollment.voice != nil || enrollment.unreadable {
                    Button("登録した声を削除", role: .destructive) { confirmDelete = true }
                        .disabled(enrollment.phase != .idle)
                        .confirmationDialog("登録した声を削除しますか？", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("削除", role: .destructive, action: enrollment.remove)
                        }
                }
            } footer: {
                Text("録音は保存しません。声の特徴を数値にした声紋はこの iPhone の本体アプリとキーボードだけで使い、iCloud には送りません。")
            }
        }
        .navigationTitle("フォーカスモード")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { enrollment.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || (phase == .inactive && enrollment.phase == .recording) { enrollment.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if enrollment.phase == .recording { enrollment.cancel() }
        }
    }
}
