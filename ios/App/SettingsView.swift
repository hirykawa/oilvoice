import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                NavigationLink { FocusView() } label: {
                    Label("フォーカスモード", systemImage: "person.wave.2")
                }
                .accessibilityIdentifier("focusSettings")
            } footer: {
                Text("自分の声を登録して、周りの話し声を拾いにくくします。")
            }
            Section("書き方") {
                Picker("書き方", selection: $settings.transcriptMode) {
                    ForEach(TranscriptMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
                if settings.transcriptMode == .verbatim {
                    Toggle("「えーと」などを取り除く", isOn: $settings.removeFillers)
                }
                Toggle("文の最後に「。」を付ける", isOn: $settings.addFinalPeriod)
            }
            Section {
                NavigationLink("モデル管理") { ModelLibraryView() }
                LabeledContent("音声認識", value: "Haas（Core ML）")
            }
            Section("サポート") {
                NavigationLink("プライバシーポリシー") { PrivacyView() }
                NavigationLink("ヘルプ・お問い合わせ") { SupportView() }
            }
            Section {
                NavigationLink("速さの記録") { SpeedView() }
            } header: { Text("診断") } footer: {
                Text("処理時間の記録は端末内で確認できます。音声や入力内容は含みません。")
            }
            Section {
                NavigationLink("ライセンス") { LicensesView() }
                LabeledContent("版", value: AppInfo.version)
            }
        }
        .navigationTitle("設定")
    }
}

/// 待ち時間の一覧。話した内容は残していない
private struct SpeedView: View {
    private let records = SpeedRecord.load()

    var body: some View {
        List {
            Section { Text(SpeedRecord.device) } footer: {
                Text("「待ち」は、「入力」を押してから文字ができるまでの時間です。「途中表示」は録音開始から最初の文字が出るまでの時間です。話した内容は記録しません。")
            }
            ForEach(records) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.1f 秒話して、待ち %.2f 秒", r.audio, r.wait)).monospacedDigit()
                    if let k = r.keyboard {
                        let model = k.reused ? "モデル再利用" :
                            String(format: k.prewarmed == true ? "先読み・開始後の準備 %.2f 秒" : "モデル準備 %.2f 秒", k.load)
                        let first = k.firstText.map { String(format: "・途中表示 %.2f 秒", $0) } ?? "・途中表示なし"
                        Text(model + first).font(.footnote).monospacedDigit()
                        if let read = k.modelRead, let prepare = k.encoderPreparation {
                            let details = String(format: "読込 %.2f 秒・初期化 %.2f 秒", read, prepare)
                            let decision = k.speedProbe.map { String(format: "・速度判定 %.3f 秒", $0) }
                                ?? (k.savedDecision == true ? "・保存した判定を使用" : "")
                            Text(details + decision).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if let streaming = k.streaming {
                            Text(streaming ? "ストリーミング" : "区間ごとに認識").font(.footnote)
                        }
                        if k.focused == true { Text("フォーカスモード").font(.footnote) }
                    }
                    let source = r.keyboard != nil ? "キーボード単体" : (r.background ? "旧版の本体（待機時）" : "旧版の本体")
                    Text("\(r.engine == "coreML" ? "Core ML" : "旧版")・\(source)・\(r.date.formatted(date: .numeric, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let e = r.error { Text(e).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("速さの記録")
    }
}

private struct PrivacyView: View {
    var body: some View {
        List {
            Section("音声と文字") {
                Text("キーボードの音声入力と声の登録にマイクを使います。音声認識はiPhone内で行い、録音や入力内容を開発者に送信しません。入力を確定すると、入力先のアプリに文字が渡ります。")
                Text("ボイスメモは選んだファイルだけを読みます。結果は画面を閉じると消えます。コピーや共有を行うと、クリップボードや選んだ共有先に文字が渡ります。")
            }
            Section("フルアクセス") {
                Text("本体とキーボードでモデル・設定・辞書・声紋を共有し、処理時間など直近30件の診断記録を端末内に残すために使います。iPhoneの設定でいつでもオフにできます。手入力にフルアクセスは不要です。")
            }
            Section("削除と同期") {
                Text("声紋は端末内に保存します。「フォーカスモード」で削除できます。録音そのものは保存しません。")
                Text("個別に登録した辞書は初期設定でiCloud Driveに同期します。「辞書」で同期を停止できます。停止後も端末とiCloudにある辞書は残ります。")
            }
            Section("外部サービス") {
                Text("モデルを取得するときはHugging Faceに接続します。下記のリンクはGitHubで開きます。")
                SwiftUI.Link("プライバシーポリシー全文", destination: AppInfo.policyURL)
            }
        }.navigationTitle("プライバシーポリシー").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SupportView: View {
    var body: some View {
        List {
            Section("音声入力ができないとき") {
                Text("iPhoneの「設定」→「アプリ」→「OilVoice」でマイクを許可し、「キーボード」でOilVoiceとフルアクセスをオンにします。通話やほかの録音を終了してから試してください。")
                Text("パスワード欄や一部のアプリではカスタムキーボードを使えません。モデルの読み込みに失敗するときは「モデル管理」で再取得してください。")
                SwiftUI.Link("使い方とよくある質問", destination: AppInfo.helpURL)
            }
            Section("不具合報告・お問い合わせ") {
                SwiftUI.Link("メールで問い合わせる", destination: URL(string: "mailto:hiryu.kawaguchi@cobuild.co.jp")!)
                Text("hiryu.kawaguchi@cobuild.co.jp").font(.footnote).textSelection(.enabled)
                Text("GitHub Issuesへの投稿は公開されます。個人情報、録音、入力した文章、辞書は載せないでください。機種、iOSのバージョン、発生した手順をお知らせください。")
                SwiftUI.Link("GitHubで問い合わせる", destination: AppInfo.issueURL)
            }
        }.navigationTitle("ヘルプ・お問い合わせ").navigationBarTitleDisplayMode(.inline)
    }
}
