import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var models = ModelManager.shared

    var body: some View {
        Form {
            Section {
                Picker("待機する時間", selection: $settings.standbyMinutes) {
                    ForEach(AppSettings.standbyChoices, id: \.self) { Text("\($0) 分").tag($0) }
                }
            } footer: {
                Text("最後に話してからこの時間は、マイクを開いたまま待ち、キーボードからすぐに話せます。その間は画面の上にオレンジの点が出ます。話していない間の音は、溜めずにその場で捨てます。")
            }
            Section("書き方") {
                Picker("書き方", selection: $settings.transcriptMode) {
                    ForEach(TranscriptMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
                Toggle("「えーと」などを取り除く", isOn: $settings.removeFillers)
                Toggle("文の最後に「。」を付ける", isOn: $settings.addFinalPeriod)
            }
            Section {
                Picker("認識の方式", selection: $settings.engine) {
                    ForEach(EngineKind.allCases) { Text($0.label).tag($0) }
                }
                if models.isReady(settings.engine.other) && models.isReady(settings.engine) {
                    Button("使っていないモデルを削除（\(settings.engine.other.size)）", role: .destructive) { models.delete(settings.engine.other) }
                }
                NavigationLink("速さの記録") { SpeedView() }
            } footer: {
                Text("キーボードから使うと認識に失敗するときは、CPU に切り替えてください。最初に使う前に、最初の画面でモデルの取得（\(settings.engine.size)）が要ります。")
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
                Text("「待ち」は、「入力」を押してから文字ができるまでの時間です。話した内容は記録しません。")
            }
            ForEach(records) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.1f 秒話して、待ち %.2f 秒", r.audio, r.wait)).monospacedDigit()
                    Text("\(EngineKind(rawValue: r.engine)?.label ?? r.engine)・\(r.background ? "キーボードから" : "アプリの中")・\(r.date.formatted(date: .numeric, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let e = r.error { Text(e).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("速さの記録")
    }
}
