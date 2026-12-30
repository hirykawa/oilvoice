import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    static var initialTab = 0
    @State private var tab = SettingsView.initialTab

    private let tabs: [(String, String)] = [
        ("一般", "gearshape"), ("ショートカット", "keyboard"), ("辞書", "character.book.closed"),
        ("AI 整形", "sparkles"), ("モデル", "cpu"), ("ライセンス", "doc.text"),
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(tabs.indices, id: \.self) { i in
                    Button { tab = i } label: {
                        Label(tabs[i].0, systemImage: tabs[i].1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(tab == i ? Color.accentColor.opacity(0.85) : .clear))
                            .foregroundColor(tab == i ? .white : .primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 170)
            .background(Color.secondary.opacity(0.08))
            Divider()
            Group {
                switch tab {
                case 1: ShortcutTab()
                case 2: DictionaryTab().padding(16)
                case 3: AITab()
                case 4: ModelTab()
                case 5: LicenseTab().padding(8)
                default: GeneralTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 540)
    }
}

// MARK: - 共通の部品

private extension Text {
    /// 説明の小さな文字（折り返して全部見せる）
    func note() -> some View {
        font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// 許可の状態と、許可していなければ「許可する…」のボタン
private struct PermissionRow: View {
    let granted: Bool
    let grantedText: String
    let neededText: String
    let request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(granted ? .green : .orange)
            Text(granted ? grantedText : neededText)
            Spacer()
            if !granted { Button("許可する…", action: request) }
        }
    }
}

// MARK: - 一般

private struct GeneralTab: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var updater = Updater.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var axTrusted = HotkeyMonitor.hasAccessibility
    @State private var screenTrusted = ScreenContext.hasPermission

    var body: some View {
        Form {
            Section("許可") {
                PermissionRow(granted: axTrusted, grantedText: "アクセシビリティ：許可済み",
                              neededText: "アクセシビリティの許可が必要です（キー操作と入力に使います）") {
                    HotkeyMonitor.promptAccessibility()
                    PrivacySettings.accessibility.open()
                }
            }
            FocusSection()
            Section("入力のしかた") {
                Picker("入力欄への入れ方", selection: $s.insertMethod) {
                    ForEach(InsertMethod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("うまく入らないアプリがあるときは、もう一方を試してください。")
                    .note()
            }
            Section("送信") {
                Toggle("最後に「送信して」と言ったら、入力後に Return を押して送信する", isOn: $s.autoSendEnabled)
                TextField("送信の合図（カンマ区切り）", text: $s.autoSendPhrases)
                    .disabled(!s.autoSendEnabled)
            }
            Section("整形") {
                Picker("書き方", selection: $s.transcriptMode) {
                    ForEach(TranscriptMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Text("「言いたかったこと」は、言い直しを除くために文を書き換えることがあります。一語一句そのまま残したいときは「話したとおり」にしてください。次の入力から反映されます。")
                    .note()
                Toggle("「えー」「あのー」などのフィラーを取り除く", isOn: $s.removeFillers)
                Toggle("文末に必ず句点（。）を付ける", isOn: $s.addFinalPeriod)
            }
            Section("画面の文字を手がかりにする") {
                Toggle("話し始めに最前面のウインドウを読み取り、そこにある語を認識で出やすくする", isOn: $s.useScreenContext)
                    .onChange(of: s.useScreenContext) { _, on in
                        if on, !ScreenContext.hasPermission { ScreenContext.requestPermission() }
                        screenTrusted = ScreenContext.hasPermission
                    }
                if s.useScreenContext {
                    PermissionRow(granted: screenTrusted, grantedText: "画面収録：許可済み",
                                  neededText: "画面収録の許可が必要です（許可したあと OilVoice を開き直してください）") {
                        ScreenContext.requestPermission()
                    }
                    Stepper("足す語の上限：\(s.screenContextLimit) 語（既定 100）", value: $s.screenContextLimit, in: 10...200, step: 10)
                    Text("読むのは音声入力を始めたディスプレイだけです（入力中のウインドウと、同じ画面の一番上のウインドウ）。ディスプレイが複数あっても、ほかの画面は読みません。語の上限が多いほど画面の語が出やすくなる一方、関係のない語に引っ張られることも増えます。")
                        .note()
                }
                Text("読み取った画像と文字は Mac の中だけで使い、保存も送信もしません。")
                    .note()
            }
            Section("マイク") {
                Toggle("雑音とエコーを抑える（Apple の音声処理）", isOn: $s.voiceProcessing)
                Text("周りがうるさいときや、スピーカーで音を出しながら話すときに。マイクによっては声がこもって認識が落ちることがあるので、そのときはオフにしてください。次の入力から反映されます。")
                    .note()
            }
            Section("効果音") {
                HStack {
                    // 選んだらその音を鳴らす。「▶」でもう一度聴ける
                    Picker("話し始めの音", selection: $s.startSound) {
                        ForEach(StartSound.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: s.startSound) { _, sound in sound.play(volume: s.startSoundVolume) }
                    Button { s.startSound.play(volume: s.startSoundVolume) } label: {
                        Image(systemName: "play.circle.fill").font(.system(size: 16))
                    }
                    .buttonStyle(.borderless)
                    .disabled(s.startSound == .off)
                    .help("鳴らしてみる")
                }
                if s.startSound != .off {
                    HStack {
                        Text("音量")
                        Slider(value: $s.startSoundVolume, in: 0.1...1) { editing in
                            if !editing { s.startSound.play(volume: s.startSoundVolume) }
                        }
                    }
                }
                Toggle("入力し終えたときの音", isOn: $s.doneSound)
                Toggle("入力できなかったときの音", isOn: $s.errorSound)
                Text("話し始めの音は、マイクが開いて声を拾えるようになった合図です。選ぶとその音が鳴り、「▶」でもう一度聴けます。").note()
            }
            Section("その他") {
                Toggle("ログイン時に起動", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
            }
            Section("アップデート") {
                if AppInfo.isDev {
                    Text("開発版（\(Updater.currentVersion)）は自動アップデートしません。製品版とは設定・許可が別です。")
                        .foregroundColor(.secondary)
                } else {
                    Toggle("新しい版を自動で確認する（1 日 1 回）", isOn: $s.autoCheckUpdates)
                    HStack {
                        Text("今の版：\(Updater.currentVersion)")
                        if !updater.status.isEmpty { Text(updater.status).foregroundColor(.secondary) }
                        Spacer()
                        if updater.available != nil {
                            Button("更新…") { updater.offerAvailable() }.disabled(updater.busy)
                        } else {
                            Button("今すぐ確認") { Task { await updater.check(userInitiated: true) } }.disabled(updater.busy)
                        }
                    }
                    Text("GitHub のリリースから新しい版をダウンロードして入れ替えます。設定・辞書・モデルはそのまま引き継がれます。")
                        .note()
                }
            }
            if !AppInfo.isDev {
                Section("利用状況") {
                    Toggle("匿名の利用状況を送る（1 日 1 回）", isOn: $s.sendUsagePing)
                    Text("使っている台数を知るために、この Mac 用のランダムな ID とアプリの版だけを TelemetryDeck に送ります。話した内容・入力した文字・画面の文字・辞書は送りません。")
                        .note()
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            let now = HotkeyMonitor.hasAccessibility
            if now != axTrusted { axTrusted = now; if now { AppDelegate.shared?.startHotkeys() } }
        }
    }
}

// MARK: - フォーカスモード（自分の声だけを聞く）

/// 自分の声を録って声紋を作る
@MainActor
final class VoiceEnrollment: ObservableObject {
    /// recording は録り始めてからの秒数
    enum State: Equatable { case idle, recording(Double), making, failed(String) }
    /// これより長くは録らない（Haas-ja-v1.5 が受け付ける登録は 60 秒まで）
    static let maxSeconds = 60.0
    /// 「読み終えた」を押せるまでの秒数
    static let minSeconds = 5.0
    /// 読み上げてもらう文。声紋は話す内容によらないので、むずかしい語を避けて、ふだん音声入力するときの調子で
    /// 読める短い文にする（朗読の調子より、実際の入力の声に近くなる）。読んで 25 秒ほど
    static let script = """
    おはようございます。今日はいい天気ですね。\
    午前中に資料をまとめて、お昼からは打ち合わせがあります。\
    終わったら、結果をメールで送っておきます。\
    来週の水曜日は三時から会議なので、それまでに準備を進めます。\
    帰りにスーパーで、牛乳とパンと卵を買って帰ろうと思います。\
    週末は家族と公園に行って、のんびり過ごす予定です。
    """

    @Published private(set) var state: State = .idle
    @Published private(set) var level: Float = 0
    @Published private(set) var registeredAt: Date? = FocusVoice.registeredAt
    private var task: Task<Void, Never>?
    private var finishRequested = false

    var isBusy: Bool {
        switch state { case .recording, .making: return true; default: return false }
    }

    func start() {
        guard !isBusy else { return }
        guard SpeechEngine.shared.isLoaded else { state = .failed("モデルを準備中です。準備ができてからもう一度押してください。"); return }
        guard !(AppDelegate.shared?.isDictating ?? false) else { state = .failed("音声入力を終えてから登録してください。"); return }
        task = Task { await run() }
    }

    func cancel() { task?.cancel() }

    /// 読み終えたので、録音を止めて声紋を作る
    func finish() { finishRequested = true }

    func remove() {
        FocusVoice.remove()
        registeredAt = nil
        state = .idle
        AppSettings.shared.focusEnabled = false
        AppSettings.shared.applyRecognitionOptions()
    }

    private func run() async {
        guard await AudioRecorder.requestPermission() else {
            state = .failed("マイクの許可が必要です（システム設定 › プライバシーとセキュリティ › マイク）。"); return
        }
        let recorder = AudioRecorder()
        recorder.feedURL = nil
        var micError: String?
        var micOpened = false
        recorder.onStartFailed = { micError = $0.localizedDescription }
        recorder.onFirstBuffer = { micOpened = true }
        do { try recorder.start() } catch { state = .failed(error.localizedDescription); return }
        finishRequested = false
        let started = Date()
        while !Task.isCancelled, !finishRequested {
            let t = Date().timeIntervalSince(started)
            if t >= Self.maxSeconds { break }
            if micError == nil, !micOpened, t > 8 { micError = "マイクが応答しません。ヘッドセットなどをつなぎ直して、もう一度試してください。" }
            if let micError { recorder.stop(); level = 0; state = .failed(micError); return }
            state = .recording(t)
            level = recorder.level
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        recorder.stop()
        level = 0
        if Task.isCancelled { state = .idle; return }
        let samples = recorder.slice(0)
        state = .making
        let modelPath = ModelManager.shared.path(for: AppSettings.shared.modelVariant).path
        let failure: String? = await Task.detached(priority: .userInitiated) {
            do {
                // 話している区間だけをつなぐ（無音や物音を声紋に混ぜない）
                let sr = SpeechEngine.sampleRate
                var speech: [Float] = []
                for (a, b) in try SpeechEngine.shared.detectRegions(samples) {
                    let from = max(0, Int(a * Double(sr))), to = min(samples.count, Int(b * Double(sr)))
                    if from < to { speech.append(contentsOf: samples[from..<to]) }
                }
                guard speech.count >= sr * 3 else {
                    return "声がほとんど聞き取れませんでした。マイクに向かって、話し続けながらもう一度登録してください。"
                }
                try SpeechEngine.makeVoice(Array(speech.prefix(sr * 60)), modelPath: modelPath, to: FocusVoice.url)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        if let failure { state = .failed(failure); return }
        DebugLog.log("focus: voice registered")
        registeredAt = FocusVoice.registeredAt
        state = .idle
        AppSettings.shared.focusEnabled = true
        AppSettings.shared.applyRecognitionOptions()
    }
}

private struct FocusSection: View {
    @ObservedObject var s = AppSettings.shared
    @StateObject private var enroll = VoiceEnrollment()

    var body: some View {
        Section("自分の声だけを聞く（フォーカスモード）") {
            Toggle("登録した自分の声を追い、周りの話し声や雑音を拾いにくくする", isOn: $s.focusEnabled)
                .disabled(enroll.registeredAt == nil || enroll.isBusy)
            HStack {
                if let at = enroll.registeredAt {
                    Text("声：\(at.formatted(date: .abbreviated, time: .shortened)) に登録")
                } else {
                    Text("声：まだ登録していません").foregroundColor(.secondary)
                }
                Spacer()
                if enroll.isBusy {
                    if case .recording(let t) = enroll.state {
                        Button("読み終えた") { enroll.finish() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(t < VoiceEnrollment.minSeconds)
                    }
                    Button("やめる") { enroll.cancel() }.disabled(enroll.state == .making)
                } else {
                    Button(enroll.registeredAt == nil ? "声を登録する…" : "登録し直す…") { enroll.start() }
                    if enroll.registeredAt != nil { Button("削除") { enroll.remove() } }
                }
            }
            switch enroll.state {
            case .recording(let t):
                HStack {
                    Image(systemName: "mic.fill").foregroundColor(.red)
                    ProgressView(value: Double(enroll.level)).frame(width: 80)
                    Text("ふだん音声入力するときの声の大きさと速さで、次の文を読んでください。読み終えたら「読み終えた」を押します。")
                        .note()
                    Spacer()
                    Text("\(Int(t)) 秒").monospacedDigit().foregroundColor(.secondary)
                }
                Text(VoiceEnrollment.script)
                    .font(.system(size: 15))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
            case .making:
                HStack { ProgressView().controlSize(.small); Text("声紋を作っています…").note() }
            case .failed(let m):
                Text(m).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
            case .idle:
                EmptyView()
            }
            Text("表示する短い文章（25 秒ほど）を読み上げた声から声紋（192 個の数）を作り、この Mac の中にだけ保存します。録音そのものは残しません。登録していない声は拾わなくなるので、自分の言葉が抜けるときは、ふだん使うマイクで登録し直すかオフにしてください。周りの声を完全に除けるわけではありません。")
                .note()
        }
    }
}

// MARK: - ショートカット

private struct ShortcutTab: View {
    @ObservedObject var s = AppSettings.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var kind: Hotkey.Kind = AppSettings.shared.hotkey.kind

    var body: some View {
        Form {
            Section("音声入力を始めるキー") {
                Picker("種類", selection: $kind) {
                    Text("同じキーを2回押す").tag(Hotkey.Kind.doubleTap)
                    Text("キーの組み合わせ").tag(Hotkey.Kind.combo)
                }
                .pickerStyle(.radioGroup)
                HStack {
                    Text("現在：")
                    Text(s.hotkey.display).font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                    Spacer()
                    Button(recording ? "キーを押してください…（Esc で中止）" : "変更") { recording ? stopRecording() : startRecording() }
                    Button("初期値に戻す") { s.hotkey = .default; kind = .doubleTap }
                }
                if kind == .doubleTap && s.hotkey.kind == .doubleTap && s.hotkey.hasSides {
                    Toggle("左右を区別しない（左\(Hotkey.sideFamilies[s.hotkey.keyCode]?.symbol ?? "") でも右\(Hotkey.sideFamilies[s.hotkey.keyCode]?.symbol ?? "") でも起動）",
                           isOn: $s.hotkey.anySide)
                }
                if kind == .doubleTap {
                    HStack {
                        Text("2回押しの間隔")
                        Slider(value: $s.doubleTapInterval, in: 0.2...0.6, step: 0.05)
                        Text(String(format: "%.2f 秒", s.doubleTapInterval)).monospacedDigit().frame(width: 60)
                    }
                    Text("例：Space を2回（既定）、右⌘ を2回、fn を2回。Space の場合、1回目に入った空白は起動時に自動で消します。")
                        .note()
                } else {
                    Text("例：⌥Space、⌃⇧D、F5。組み合わせのキーは入力欄には届きません。")
                        .note()
                }
            }
            Section("入力中のキー") {
                LabeledContent("確定して入力", value: "Return")
                LabeledContent("取り消し", value: "Esc")
                LabeledContent("確定して送信", value: "最後に「送信して」と言う")
            }
        }
        .formStyle(.grouped)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        HotkeyMonitor.paused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            let code = UInt16(e.keyCode)
            if e.type == .keyDown && code == KeyCode.escape && kind == .doubleTap { stopRecording(); return nil }
            if e.type == .flagsChanged {
                // 修飾キー単体は2回押しのときだけ使える
                guard kind == .doubleTap, Hotkey.modifierKeyCodes.contains(code) else { return e }
                let pressed = e.modifierFlags.intersection([.command, .option, .control, .shift, .function, .capsLock]).isEmpty == false
                guard pressed else { return e }
                // 「左右を区別しない」は登録し直しても引き継ぐ
                s.hotkey = Hotkey(kind: .doubleTap, keyCode: code, modifiers: 0, label: Hotkey.name(forKeyCode: code, characters: nil),
                                  anySide: s.hotkey.anySide)
                stopRecording()
                return nil
            }
            let label = Hotkey.name(forKeyCode: code, characters: e.charactersIgnoringModifiers)
            if kind == .doubleTap {
                s.hotkey = Hotkey(kind: .doubleTap, keyCode: code, modifiers: 0, label: label)
            } else {
                let mods = UInt64(CGEventFlags(rawValue: UInt64(cgFlags(e.modifierFlags))).rawValue) & Hotkey.modifierMask
                if mods == 0 && !KeyCode.functionKeys.contains(code) { NSSound.beep(); return nil }  // 修飾キーなしの普通のキーは不可
                s.hotkey = Hotkey(kind: .combo, keyCode: code, modifiers: mods, label: label)
            }
            stopRecording()
            return nil
        }
    }

    private func cgFlags(_ f: NSEvent.ModifierFlags) -> UInt64 {
        var r: UInt64 = 0
        if f.contains(.command) { r |= CGEventFlags.maskCommand.rawValue }
        if f.contains(.option) { r |= CGEventFlags.maskAlternate.rawValue }
        if f.contains(.control) { r |= CGEventFlags.maskControl.rawValue }
        if f.contains(.shift) { r |= CGEventFlags.maskShift.rawValue }
        return r
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
        HotkeyMonitor.paused = false
    }
}

// MARK: - 辞書

private struct DictionaryTab: View {
    @ObservedObject var s = AppSettings.shared
    @State private var section = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("固有名詞や専門用語を登録すると、認識しやすくなり、その表記で入力されます。語を一つずつ登録するほかに、辞書の JSON ファイルをライブラリとして参照できます（ファイルを編集すれば、そのまま反映されます）。")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $section) {
                Text("個別に登録（\(s.dictionary.count) 語）").tag(0)
                Text("ライブラリ（\(s.dictionaryLibraries.count) ファイル）").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden()
            if section == 0 {
                DictionarySyncView()
                DictionaryEntriesView()
            } else { DictionaryLibrariesView() }
            Divider()
            HStack {
                Text("強める度合い")
                Slider(value: $s.keywordsAlpha, in: 0.5...4, step: 0.5).frame(width: 140)
                Text(String(format: "%.1f", s.keywordsAlpha)).monospacedDigit()
                Spacer()
                Text("使っている語：\(s.effectiveDictionary.count) 語").note()
            }
            Text("強めすぎると、言っていない語が出やすくなります。同じ表記の語は、個別に登録したものが優先されます。")
                .note()
        }
    }
}

/// 個別に登録した語
private struct DictionaryEntriesView: View {
    @ObservedObject var s = AppSettings.shared
    @State private var written = ""
    @State private var readings = ""
    @State private var selection: DictionaryEntry.ID?
    @State private var pending: [DictionaryEntry]?
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("表記（例：GitHub）", text: $written)
                TextField("読み（例：ギットハブ）", text: $readings)
                Button("追加") { add() }.disabled(written.trimmingCharacters(in: .whitespaces).isEmpty).keyboardShortcut(.defaultAction)
            }
            Table($s.dictionary, selection: $selection) {
                TableColumn("表記") { $e in TextField("", text: $e.written) }
                TableColumn("読み") { $e in TextField("", text: $e.readings) }
                TableColumn("認識を強める") { $e in Toggle("", isOn: $e.boost).labelsHidden() }.width(90)
            }
            HStack {
                Button("選んだ語を削除") { s.dictionary.removeAll { $0.id == selection } }.disabled(selection == nil)
                Spacer()
                Button("AI への指示をコピー") {
                    Pasteboard.copy(DictionaryTransfer.prompt(s.dictionary))
                    status = "コピーしました。Claude か ChatGPT に貼り付けて、最後に頼みたいことを書いてください。"
                }
                Button("クリップボードから読み込む") { load(Pasteboard.string) }
                Button("ファイルに書き出す") { DictionaryTransfer.save(s.dictionary) }
            }
            Text(status.isEmpty
                 ? "読みはカタカナかひらがなで、複数あればカンマで区切ります。「認識を強める」をオフにすると、認識結果の置換（読み → 表記）だけを行います。Claude・ChatGPT で編集するときは、「AI への指示をコピー」で頼み、返ってきた JSON をコピーして「クリップボードから読み込む」を押します。"
                 : status)
                .note()
        }
        .alert("辞書を読み込む", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("追加・更新する") { apply(replace: false) }
            Button("置き換える（今の語を消す）", role: .destructive) { apply(replace: true) }
            Button("キャンセル", role: .cancel) { pending = nil }
        } message: {
            Text("\(pending?.count ?? 0) 語を読み込みます。\n「追加・更新する」は、同じ表記の語だけ更新して、残りは今の語（\(s.dictionary.count) 語）に足します。「置き換える」は、今の語を消してこの語だけにします。")
        }
    }

    private func load(_ text: String?) {
        guard let text else { status = "クリップボードが空です。"; return }
        guard let list = DictionaryTransfer.parse(text) else {
            status = "辞書の JSON として読めませんでした。返答の JSON 部分だけをコピーしているか確認してください。"
            return
        }
        pending = list
    }

    private func apply(replace: Bool) {
        guard let list = pending else { return }
        s.dictionary = replace ? list : s.dictionary.merging(list)
        status = "\(list.count) 語を読み込みました（個別に登録した語：\(s.dictionary.count) 語）。"
        pending = nil
    }

    private func add() {
        let w = written.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        s.dictionary.append(DictionaryEntry(written: w, readings: readings.trimmingCharacters(in: .whitespaces)))
        written = ""; readings = ""
    }
}

/// 参照する辞書ファイル
private struct DictionaryLibrariesView: View {
    @ObservedObject var s = AppSettings.shared
    @State private var selection: DictionaryLibrary.ID?
    /// 画面を描き直して、ファイルの状態を読み直すため
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table($s.dictionaryLibraries, selection: $selection) {
                TableColumn("使う") { $l in Toggle("", isOn: $l.enabled).labelsHidden() }.width(36)
                TableColumn("ファイル") { $l in
                    Text(l.name).help(l.path)
                }
                TableColumn("状態") { $l in
                    let (text, ok) = state(l)
                    Text(text).foregroundColor(ok ? .secondary : .red)
                }.width(170)
            }
            .id(refresh)
            HStack {
                Button("ファイルを追加…") { addFiles() }
                Button("参照をやめる") { s.dictionaryLibraries.removeAll { $0.id == selection } }.disabled(selection == nil)
                Button("Finder で表示") {
                    if let l = s.dictionaryLibraries.first(where: { $0.id == selection }) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: l.path)])
                    }
                }.disabled(selection == nil)
                Button("上へ") { move(-1) }.disabled(selection == nil)
                Button("下へ") { move(1) }.disabled(selection == nil)
                Spacer()
                Button("読み直す") { refresh += 1 }
            }
            Text("ファイルの中身は取り込まず、場所だけを覚えます。音声入力のたびにファイルを読むので、ファイルを編集すれば次の入力から反映されます（ファイルを動かしたり名前を変えたりしたら、追加し直してください）。同じ表記の語は、下にあるファイルのものが使われます。「参照をやめる」でファイル自体は消えません。")
                .note()
        }
        .onAppear { refresh += 1 }
    }

    private func state(_ l: DictionaryLibrary) -> (String, Bool) {
        switch DictionaryLibraryLoader.load(l.path) {
        case .ok(let list): return ("\(list.count) 語" + (l.enabled ? "" : "（使っていない）"), true)
        case .missing: return ("ファイルが見つかりません", false)
        case .invalid: return ("辞書の JSON として読めません", false)
        }
    }

    private func addFiles() {
        for url in DictionaryTransfer.chooseFiles() {
            let path = url.standardizedFileURL.path
            if s.dictionaryLibraries.contains(where: { $0.path == path }) { continue }
            s.dictionaryLibraries.append(DictionaryLibrary(path: path))
        }
        refresh += 1
    }

    private func move(_ d: Int) {
        guard let i = s.dictionaryLibraries.firstIndex(where: { $0.id == selection }) else { return }
        let j = i + d
        guard s.dictionaryLibraries.indices.contains(j) else { return }
        s.dictionaryLibraries.swapAt(i, j)
    }
}

// MARK: - AI 整形

private struct AITab: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var auth = ChatGPTAuth.shared
    @State private var testInput = "えーと、明日の会議なんですけど、あのー、10時からに変更でお願いします"
    @State private var testOutput = ""
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                Toggle("AI で整形する", isOn: Binding(
                    get: { s.aiProvider != .none },
                    set: { s.aiProvider = $0 ? .chatgpt : .none }
                ))
                Text("確定したときに、文字起こしを AI で読みやすく整えてから入力します。音声はクラウドに送らず、文字だけを送ります。")
                    .note()
            }
            if s.aiProvider == .chatgpt {
                Section("ChatGPT") {
                    HStack {
                        if let t = auth.tokens {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                            Text("ログイン中\(t.email.map { "：\($0)" } ?? "")")
                            Spacer()
                            Button("ログアウト") { auth.logout() }
                        } else {
                            Text("ChatGPT アカウントでログインすると、Plus / Pro などのサブスク枠で整形できます。")
                            Spacer()
                            Button("ChatGPT でログイン") { auth.login() }
                        }
                    }
                    if !auth.status.isEmpty { Text(auth.status).note() }
                    ModelField(title: "モデル", value: $s.chatgptModel, options: AIFormatter.chatgptModels)
                    Picker("推論の強さ", selection: $s.chatgptReasoning) {
                        Text("指定しない").tag("")
                        Text("low（速い）").tag("low")
                        Text("medium").tag("medium")
                    }
                }
            }
            if s.aiProvider != .none {
                Section("文脈") {
                    Toggle("入力欄のカーソルの前の文（最大 \(InputContext.maxBefore) 文字）も参考として送る", isOn: $s.aiSendSurroundingText)
                    Text("前の文に合わせて、同音異義語や表記を直しやすくなります。入力先のアプリ名はいつも送ります。パスワード欄の文字は送りません。")
                        .note()
                }
                Section("指示") {
                    TextEditor(text: $s.aiPrompt).font(.system(size: 12)).frame(height: 110)
                    HStack {
                        Button("初期値に戻す") { s.aiPrompt = AppSettings.defaultPrompt }
                        Spacer()
                        Text("タイムアウト")
                        Stepper(String(format: "%.0f 秒", s.aiTimeout), value: $s.aiTimeout, in: 3...60, step: 1)
                    }
                }
                Section("試す") {
                    TextField("入力", text: $testInput)
                    HStack {
                        Button(testing ? "整形中…" : "整形してみる") { test() }.disabled(testing || !AIFormatter.isAvailable(s))
                        Text(testOutput).textSelection(.enabled).font(.callout)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func test() {
        testing = true
        testOutput = ""
        Task {
            do { let r = try await AIFormatter.format(testInput, settings: s); await MainActor.run { testOutput = r } }
            catch { await MainActor.run { testOutput = "失敗：\(error.localizedDescription)" } }
            await MainActor.run { testing = false }
        }
    }
}

private struct ModelField: View {
    let title: String
    @Binding var value: String
    let options: [String]
    var body: some View {
        HStack {
            TextField(title, text: $value)
            Menu("選ぶ") { ForEach(options, id: \.self) { o in Button(o) { value = o } } }.fixedSize()
        }
    }
}

// MARK: - モデル

private struct ModelTab: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var m = ModelManager.shared

    var body: some View {
        Form {
            Section("音声認識モデル：Haas-ja-v1.5（Third Intelligence、Apache-2.0）") {
                Picker("量子化", selection: $s.modelVariant) {
                    ForEach(ModelVariant.allCases) { v in
                        Text(v.label + (m.isInstalled(v) ? "  ✓" : "")).tag(v)
                    }
                }
                .onChange(of: s.modelVariant) { AppDelegate.shared?.prepareModel() }
                Text("精度はどれもほぼ同じ（FLEURS 日本語の CER 4.4% 前後）で、速さも変わりません。小さいほどメモリが少なくて済みます。")
                    .note()
                HStack {
                    statusView
                    Spacer()
                    Button("Finder で開く") { NSWorkspace.shared.open(m.directory) }
                }
                ForEach(ModelVariant.allCases.filter { m.isInstalled($0) && $0 != s.modelVariant }) { v in
                    HStack {
                        Text(v.fileName).font(.caption)
                        Spacer()
                        Button("削除") { m.delete(v) }
                    }
                }
            }
            Section("動作") {
                LabeledContent("実行エンジン", value: "speech.cpp \(String(cString: speech_version())) ・ Metal（GPU）")
                LabeledContent("音声区間検出", value: "Silero VAD v6.2（MIT）")
                LabeledContent("処理", value: "すべて Mac の中で処理します（AI 整形を除く）")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var statusView: some View {
        switch m.state {
        case .idle: Text("待機中").foregroundColor(.secondary)
        case .downloading(let l, let p):
            HStack { Text("\(l) をダウンロード中"); ProgressView(value: p).frame(width: 140); Text("\(Int(p * 100))%").monospacedDigit() }
        case .verifying(let l): Text("\(l) を確認中…")
        case .ready: Label(SpeechEngine.shared.isLoaded ? "読み込み済み" : "準備できました", systemImage: "checkmark.circle.fill").foregroundColor(.green)
        case .failed(let e):
            HStack { Text("失敗：\(e)").foregroundColor(.red); Button("再試行") { AppDelegate.shared?.prepareModel() } }
        }
    }
}

// MARK: - ライセンス

private struct LicenseTab: View {
    private var text: String {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              var s = try? String(contentsOf: url, encoding: .utf8) else { return "THIRD_PARTY_NOTICES.md が見つかりません" }
        if let dir = Bundle.main.url(forResource: "Licenses", withExtension: nil),
           let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if let body = try? String(contentsOf: f, encoding: .utf8) {
                    s += "\n\n────────────────────────\n\(f.lastPathComponent)\n────────────────────────\n\n\(body)"
                }
            }
        }
        return s
    }

    var body: some View {
        ScrollView {
            Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }
}
