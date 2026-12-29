import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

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
                NavigationLink("ライセンス") { LicensesView() }
                LabeledContent("版", value: AppInfo.version)
            }
        }
        .navigationTitle("設定")
    }
}

private struct LicensesView: View {
    private static let texts: [String] = {
        let b = Bundle.main
        let files = [b.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")].compactMap { $0 }
            + (b.urls(forResourcesWithExtension: "txt", subdirectory: "LICENSES") ?? []).sorted { $0.path < $1.path }
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(Self.texts.indices, id: \.self) { Text(Self.texts[$0]).font(.caption.monospaced()).textSelection(.enabled) }
            }
            .padding()
        }
        .navigationTitle("ライセンス")
    }
}
