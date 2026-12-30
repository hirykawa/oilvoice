import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("書き方") {
                Picker("書き方", selection: $settings.transcriptMode) {
                    ForEach(TranscriptMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
                Toggle("「えーと」などを取り除く", isOn: $settings.removeFillers)
                Toggle("文の最後に「。」を付ける", isOn: $settings.addFinalPeriod)
            }
            Section {
                LabeledContent("音声認識", value: "Haas（Core ML）")
                NavigationLink("速さの記録") { SpeedView() }
            } footer: {
                Text("録音と文字起こしは、キーボードで「話す」を押したときだけ、iPhone 内で行います。")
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
                        let model = k.reused ? "モデル再利用" : String(format: "モデル準備 %.2f 秒", k.load)
                        let first = k.firstText.map { String(format: "・途中表示 %.2f 秒", $0) } ?? "・途中表示なし"
                        Text(model + first).font(.footnote).monospacedDigit()
                        if let streaming = k.streaming {
                            Text(streaming ? "ストリーミング" : "区間ごとに認識").font(.footnote)
                        }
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
