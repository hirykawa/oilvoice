import AppKit
import Combine
import SwiftUI

@main
enum Main {
    static func main() {
        if let p = AppInfo.screenDumpPath { ScreenContext.dump(path: p) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private let hotkeys = HotkeyMonitor()
    private let dictation = DictationController()
    /// 音声入力の途中か（声の登録とマイクを取り合わないように）
    var isDictating: Bool { dictation.isActive }
    private var overlay: OverlayPanel!
    private var settingsWindow: NSWindow?
    private var fileWindow: NSWindow?
    private var bag = Set<AnyCancellable>()
    private var modelTask: Task<Void, Never>?
    private var statusDrop: StatusItemDropTarget?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        if let tab = AppInfo.openSettingsTab { SettingsView.initialTab = tab }
        speech_log_set(nil, nil)

        statusItem = NSStatusBar.system.statusItem(withLength: AppInfo.isDev ? NSStatusItem.variableLength : NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: AppInfo.name)
        if AppInfo.isDev {
            // 開発版はアイコンの横に「Dev」と出して、製品版と見分ける
            statusItem.button?.title = "Dev"
            statusItem.button?.imagePosition = .imageLeading
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        // アイコンに音声ファイルやボイスメモの録音をドロップすると、文字起こしの窓を開いて始める
        if let button = statusItem.button {
            statusDrop = StatusItemDropTarget(button: button) { [weak self] url in self?.transcribe(url) }
        }

        overlay = OverlayPanel(controller: dictation)
        let testMode = AppInfo.isTestMode
        // テストモードではパネルを出さない（使っている人の画面を邪魔しない）
        dictation.onShow = { [weak self] in if !testMode { self?.overlay.present() } }
        dictation.onHide = { [weak self] in self?.overlay.dismiss() }
        dictation.onActiveChanged = { [weak self] active in
            self?.hotkeys.sessionActive = active
            self?.hotkeys.targetPid = active ? self?.dictation.target?.pid : nil
            self?.statusItem.button?.image = NSImage(systemSymbolName: active ? "waveform.circle.fill" : "waveform",
                                                     accessibilityDescription: AppInfo.name)
        }
        hotkeys.onTrigger = { [weak self] in self?.toggle() }
        hotkeys.onConfirm = { [weak self] in self?.dictation.confirm() }
        hotkeys.onCancel = { [weak self] in self?.dictation.cancel() }

        // アクセシビリティ（キー監視・入力）とマイクの許可
        if testMode {
            // テストモード：キー監視をしない（テスト中の Return で入力欄に入らないように）
        } else if HotkeyMonitor.hasAccessibility {
            startHotkeys()
        } else {
            HotkeyMonitor.promptAccessibility()
            openSettings()
        }
        if !testMode { Task { _ = await AudioRecorder.requestPermission() } }
        // 画面の文字を手がかりにする（既定でオン）：画面収録の許可を一度だけ尋ねる。断られたら、設定画面から許可できる
        if !testMode, AppSettings.shared.useScreenContext,
           !ScreenContext.hasPermission, !UserDefaults.standard.bool(forKey: "screenCapturePrompted") {
            UserDefaults.standard.set(true, forKey: "screenCapturePrompted")
            CGRequestScreenCaptureAccess()
        }

        prepareModel()
        if !testMode { MainActor.assumeIsolated { Updater.shared.start(); UsagePing.shared.start(); DictionarySync.shared.refresh() } }
        if AppInfo.openSettingsTab != nil { openSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeys.stop()
        // Metal はモデルを解放せずに終わると abort するので、必ず解放する
        SpeechEngine.shared.unload()
    }

    func startHotkeys() {
        if !hotkeys.start() { NSLog("OilVoice: event tap could not be created") }
    }

    func toggle() {
        if dictation.phase == .listening || dictation.isFinishing { dictation.confirm() } else { dictation.start() }
    }

    /// モデルを揃えて読み込む
    func prepareModel() {
        modelTask?.cancel()
        let variant = AppSettings.shared.modelVariant
        let mm = ModelManager.shared
        modelTask = Task.detached(priority: .userInitiated) {
            do {
                try await mm.ensure(variant)
                try SpeechEngine.shared.load(asrPath: mm.path(for: variant).path, vadPath: mm.vadPath.path)
                DebugLog.log("model loaded: \(variant.rawValue)")
                await MainActor.run {
                    mm.state = .ready; mm.objectWillChange.send()
                    if let dir = AppInfo.evalDirectory { Evaluator(dictation: self.dictation, directory: dir).run() }
                    else if AppInfo.autoStart { self.dictation.start() }
                    else { self.recommendFocusIfNeeded() }
                }
            } catch {
                if AppInfo.evalDirectory != nil {
                    FileHandle.standardError.write(Data("モデルを読み込めません: \(error.localizedDescription)\n".utf8))
                    exit(1)
                }
                await MainActor.run { mm.state = .failed(error.localizedDescription) }
            }
        }
    }

    // MARK: - メニュー

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = AppSettings.shared
        let state: String
        switch ModelManager.shared.state {
        case .downloading(let l, let p): state = "\(l) をダウンロード中 \(Int(p * 100))%"
        case .verifying: state = "モデルを確認中…"
        case .failed(let e): state = "エラー：\(e)"
        default: state = SpeechEngine.shared.isLoaded ? "準備完了（\(s.hotkey.display)で開始）" : "モデルを読み込み中…"
        }
        let st = NSMenuItem(title: state, action: nil, keyEquivalent: "")
        st.isEnabled = false
        menu.addItem(st)
        if !HotkeyMonitor.hasAccessibility {
            menu.addItem(item("⚠︎ アクセシビリティを許可する…", #selector(openSettings)))
        }
        menu.addItem(.separator())
        menu.addItem(item(dictation.isActive ? "確定して入力" : "音声入力を開始", #selector(menuToggle)))
        menu.addItem(item("音声ファイルを文字起こし…", #selector(openFileTranscription)))
        menu.addItem(voiceMemoMenuItem())
        let recent = History.shared.items
        if !recent.isEmpty {
            let sub = NSMenu()
            for t in recent {
                let title = t.count > 40 ? String(t.prefix(40)) + "…" : t
                let it = NSMenuItem(title: title, action: #selector(copyHistory(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = t
                sub.addItem(it)
            }
            let h = NSMenuItem(title: "最近の入力をコピー", action: nil, keyEquivalent: "")
            h.submenu = sub
            menu.addItem(h)
        }
        menu.addItem(.separator())
        if AppInfo.isDev {
            // 開発版は自動アップデートしない（製品版に置き換わってしまうため）
        } else if let r = MainActor.assumeIsolated({ Updater.shared.available }) {
            menu.addItem(item("新しい版（\(r.version)）に更新…", #selector(installUpdate)))
        } else {
            menu.addItem(item("アップデートを確認…", #selector(checkForUpdates)))
        }
        menu.addItem(item("設定…", #selector(openSettings), key: ","))
        menu.addItem(item("\(AppInfo.name) を再起動", #selector(relaunch)))
        menu.addItem(item("\(AppInfo.name) を終了", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        return it
    }

    @objc private func menuToggle() {
        // メニューを閉じて元のアプリにフォーカスが戻ってから
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.toggle() }
    }

    @objc private func checkForUpdates() {
        Task { await Updater.shared.check(userInitiated: true) }
    }

    @objc private func installUpdate() {
        MainActor.assumeIsolated { Updater.shared.offerAvailable() }
    }

    @objc private func copyHistory(_ sender: NSMenuItem) {
        if let t = sender.representedObject as? String { Pasteboard.copy(t) }
    }

    /// 起動してモデルの準備ができたとき、自分の声を登録していなければフォーカスモードを勧める。
    /// 「今後表示しない」を選ぶまで、起動のたびに勧める
    private func recommendFocusIfNeeded() {
        let d = UserDefaults.standard
        guard !AppInfo.isTestMode, !FocusVoice.exists, !d.bool(forKey: "focusRecommendDismissed"),
              HotkeyMonitor.hasAccessibility,   // 許可の案内を出している起動では重ねない
              !dictation.isActive else { return }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "自分の声を登録しませんか"
        a.informativeText = """
        表示する短い文章（25 秒ほど）を読み上げて声を登録すると、フォーカスモードでその声を追って認識し、周りの話し声やテレビの音を拾いにくくなります。
        登録した声は声紋（192 個の数）にして、この Mac の中にだけ保存します。録音そのものは残しません。
        あとからでも「設定 › 一般 › 自分の声だけを聞く」で登録できます。
        """
        a.addButton(withTitle: "登録する…")
        a.addButton(withTitle: "あとで")
        a.addButton(withTitle: "今後表示しない")
        switch a.runModal() {
        case .alertFirstButtonReturn:
            SettingsView.initialTab = 0
            openSettings()
        case .alertThirdButtonReturn:
            d.set(true, forKey: "focusRecommendDismissed")
        default:
            break
        }
    }

    @objc func openSettings() {
        settingsWindow = showWindow(settingsWindow, title: "\(AppInfo.name) 設定", view: SettingsView())
    }

    /// 「ボイスメモを文字起こし」：最近の録音を並べる。許可がなければ許可の案内にする
    private func voiceMemoMenuItem() -> NSMenuItem {
        let top = NSMenuItem(title: "ボイスメモを文字起こし", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if !VoiceMemos.hasAccess {
            sub.addItem(item("フルディスクアクセスを許可する…", #selector(openVoiceMemoPrivacy)))
            let note = NSMenuItem(title: "許可したあと「\(AppInfo.name) を再起動」を選んでください", action: nil, keyEquivalent: "")
            note.isEnabled = false
            sub.addItem(note)
        } else {
            let memos = VoiceMemos.recent(limit: 20)
            if memos.isEmpty {
                let none = NSMenuItem(title: "録音が見つかりません", action: nil, keyEquivalent: "")
                none.isEnabled = false
                sub.addItem(none)
            }
            for m in memos {
                let it = NSMenuItem(title: m.menuTitle, action: #selector(transcribeVoiceMemo(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = m.url
                it.toolTip = m.title
                sub.addItem(it)
            }
        }
        top.submenu = sub
        return top
    }

    @objc private func openVoiceMemoPrivacy() { VoiceMemos.openPrivacySettings() }

    @objc private func transcribeVoiceMemo(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        transcribe(url, title: sender.toolTip)
    }

    /// 文字起こしの窓を開いて、そのファイルを文字起こしする
    func transcribe(_ url: URL, title: String? = nil) {
        openFileTranscription()
        FileTranscriber.shared.run(url, title: title)
    }

    @objc func openFileTranscription() {
        fileWindow = showWindow(fileWindow, title: "音声ファイルを文字起こし", view: FileTranscriptionView(), resizable: true)
    }

    private func showWindow<V: View>(_ existing: NSWindow?, title: String, view: V, resizable: Bool = false) -> NSWindow {
        if let w = existing {
            bringToFront(w)
            return w
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let w = NSWindow(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        w.title = title
        w.contentView = NSHostingView(rootView: view)
        w.isReleasedWhenClosed = false
        // マウスのある画面の中央に出す
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let size = w.frame.size
            w.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2))
        } else {
            w.center()
        }
        // 閉じたら、ほかに開いている窓がなければ Dock から消す（窓は使い回すので、知らせは作ったときに一度だけ受ける）
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            DispatchQueue.main.async {
                let others = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0 !== w && $0.styleMask.contains(.titled) }
                if others.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
        bringToFront(w)
        return w
    }

    /// 常駐アプリでも確実に前面に出す（macOS 14 以降は activate(ignoringOtherApps:) が効かないことがある）
    private func bringToFront(_ w: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    /// 終了を待ってから起動し直す（画面収録などの許可は、起動し直すまで効かない）
    @objc private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; open \"$1\"",
                       String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try p.run() } catch { DebugLog.log("relaunch failed: \(error.localizedDescription)"); return }
        DebugLog.log("relaunch")
        AppSettings.shared.save()
        NSApp.terminate(nil)
    }
}

/// メニューバーのアイコンへのドロップを受ける。
/// アイコンの窓にドラッグの種類を登録すると、窓がドラッグの知らせを delegate に回す
final class StatusItemDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let onDrop: (URL) -> Void

    init(button: NSStatusBarButton, onDrop: @escaping (URL) -> Void) {
        self.button = button
        self.onDrop = onDrop
        super.init()
        button.window?.registerForDraggedTypes(AudioDrop.types)
        button.window?.delegate = self
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard AudioDrop.canAccept(sender) else { return [] }
        button?.highlight(true)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        AudioDrop.canAccept(sender) ? .copy : []
    }

    func draggingExited(_ sender: NSDraggingInfo?) { button?.highlight(false) }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        return AudioDrop.receive(sender, handler: onDrop)
    }
}
