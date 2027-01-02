import XCTest

/// ほかのアプリの入力欄で、OilVoice キーボードから話して文字が入るまでを通しで確かめる（シミュレータ用）。
/// 準備（モデルの配置・キーボードの追加・マイクの代わりの音声）は ios/test.sh が行う。
final class KeyboardFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let host = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")

    override func setUp() { continueAfterFailure = false }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    private func launchApp(feed: Bool = true) {
        let env = ProcessInfo.processInfo.environment
        if feed { app.launchEnvironment["OILVOICE_FEED"] = env["OILVOICE_FEED"] }
        app.launch()
    }

    /// 話した文字が外に送られないように、手元だけで開くページ（UITests/page）の入力欄を使う
    private var field: XCUIElement { host.webViews.textViews.firstMatch }

    /// Safari で試験のページを開き、OilVoice キーボードに切り替える
    private func openHostKeyboard() -> XCUIElement {
        XCUIDevice.shared.system.open(URL(string: ProcessInfo.processInfo.environment["OILVOICE_PAGE"] ?? "http://127.0.0.1:8765/")!)
        XCTAssertTrue(host.wait(for: .runningForeground, timeout: 15))
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        if !host.keyboards.firstMatch.waitForExistence(timeout: 4) { field.tap() }
        let main = host.buttons["main"]
        for _ in 0..<6 where !main.waitForExistence(timeout: 2) {
            for label in ["続ける", "Continue"] where host.buttons[label].exists { host.buttons[label].tap() }
            // 短いタップは直前のキーボードと行き来するだけなので、長押しして一覧から選ぶ
            for label in ["次のキーボード", "Next keyboard"] where host.buttons[label].exists {
                host.buttons[label].press(forDuration: 1)
                let item = host.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'OilVoice'")).firstMatch
                if item.waitForExistence(timeout: 2) { item.tap() }
                break
            }
        }
        XCTAssertTrue(main.waitForExistence(timeout: 3), "OilVoice キーボードに切り替えられない")
        return main
    }

    /// 認識モデルを取得する（入っていれば飛ばす。約 0.67 GB あるので、最初の 1 回は数分かかる）
    func test0DownloadModel() throws {
        launchApp()
        let get = app.buttons["取得"]
        try XCTSkipUnless(get.waitForExistence(timeout: 5), "取得済み")
        get.tap()
        shot("0-download")
        XCTAssertTrue(app.staticTexts["モデル取得済み"].waitForExistence(timeout: 900))
        shot("0-ready")
    }

    /// 専用シミュレータで、フォルダを選ばず同期を切り替えられる。
    func testDictionaryCloudToggle() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("実機の同期設定は変更しない")
        #else
        launchApp()
        app.swipeUp()
        app.staticTexts["辞書"].firstMatch.tap()
        let toggle = app.switches["dictionaryCloudToggle"].switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let initial = toggle.value as? String
        let button = app.buttons["今すぐ同期"]
        if initial == "1" { toggle.tap() }
        XCTAssertFalse(button.exists)
        toggle.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["辞書"].exists)
        shot("12-dictionary-cloud")
        app.terminate()
        launchApp()
        app.swipeUp()
        app.staticTexts["辞書"].firstMatch.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 3))
        shot("13-dictionary-local")
        app.terminate()
        launchApp()
        app.swipeUp()
        app.staticTexts["辞書"].firstMatch.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(button.exists)
        if initial == "1" { toggle.tap() }
        #endif
    }

    /// 登録はシミュレータ上の読み上げ音声だけで行う。登録済みの場合は触らない。
    func testFocusEnrollment() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("実機の声紋は変更しない")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OILVOICE_FEED"] != nil)
        app.launchEnvironment["OILVOICE_TEST_KEYBOARD"] = "1"
        app.launchEnvironment["OILVOICE_TEST_ENROLLMENT"] = "1"
        func settings() {
            launchApp()
            app.swipeUp()
            app.staticTexts["設定"].firstMatch.tap()
        }
        let link = app.buttons["focusSettings"]
        let record = app.buttons["focusRecord"]
        let finish = app.buttons["focusFinish"]
        let toggle = app.switches["focusToggle"].switches.firstMatch
        settings()
        link.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        try XCTSkipIf(toggle.isEnabled || app.buttons["登録した声を削除"].exists, "登録済み")
        if app.buttons["focusDownload"].exists { app.buttons["focusDownload"].tap() }
        XCTAssertTrue(record.waitForExistence(timeout: 180))
        record.tap()
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        app.buttons["キャンセル"].tap()
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        XCTAssertFalse(toggle.isEnabled)
        record.tap()
        finish.tap()
        XCTAssertTrue(app.buttons["登録した声を削除"].waitForExistence(timeout: 90))
        XCTAssertEqual(toggle.value as? String, "1")
        shot("14-focus")
        toggle.tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)], timeout: 5)
        toggle.tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)], timeout: 5)
        app.terminate()
        let main = openHostKeyboard()
        let before = sentences
        main.tap()
        waitLabel(main, "入力")
        sleep(3)
        main.tap()
        waitLabel(main, "話す", 60)
        waitForInsertion(after: before)
        XCTAssertEqual(app.state, .notRunning)
        settings()
        app.staticTexts["速さの記録"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["フォーカスモード"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        link.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.buttons["登録した声を削除"].tap()
        app.buttons["削除"].tap()
        XCTAssertTrue(app.buttons["登録した声を削除"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(toggle.isEnabled)
        #endif
    }

    /// M4A を共有するテスト用アプリから、iOS の共有メニュー経由で実際に開く。
    func testMemoShare() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("シミュレータ用")
        #else
        guard let id = ProcessInfo.processInfo.environment["OILVOICE_SHARE_HOST"] else {
            throw XCTSkip("共有元の試験用アプリが必要です")
        }
        let sender = XCUIApplication(bundleIdentifier: id)
        launchApp()
        XCTAssertTrue(app.buttons["openMemo"].waitForExistence(timeout: 5))
        app.terminate()
        sender.launch()
        let target = sender.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'OilVoice'")).firstMatch
        if !target.waitForExistence(timeout: 3), sender.cells["その他"].exists {
            sender.cells["その他"].tap()
        }
        if !target.waitForExistence(timeout: 4) {
            shot("15-memo-share")
            print(sender.debugDescription.suffix(4100))
        }
        XCTAssertTrue(target.exists)
        target.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let start = app.buttons["startMemo"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        shot("16-memo-ready")
        start.tap()
        XCTAssertTrue(app.buttons["全文をコピー"].waitForExistence(timeout: 120))
        shot("17-memo-result")
        XCTAssertTrue(app.staticTexts["文字起こしが完了しました"].exists)
        let transcript = app.staticTexts["memoTranscript"]
        XCTAssertTrue(transcript.label.contains("音声入力を使うと"))
        XCTAssertTrue(transcript.label.contains("送信"))
        app.buttons["閉じる"].tap()
        XCTAssertTrue(app.buttons["結果を破棄"].waitForExistence(timeout: 3))
        shot("18-memo-protect")
        app.alerts.buttons["キャンセル"].tap()
        XCTAssertTrue(transcript.exists)
        app.buttons["閉じる"].tap()
        app.buttons["結果を破棄"].tap()
        XCTAssertTrue(app.buttons["openMemo"].waitForExistence(timeout: 5))
        app.buttons["openMemo"].tap()
        XCTAssertTrue(app.buttons["pickMemo"].waitForExistence(timeout: 5))
        XCTAssertFalse(transcript.exists)
        #endif
    }

    /// ライセンスの一覧と本文が出る
    func testLicenses() {
        launchApp()
        app.swipeUp()
        app.staticTexts["設定"].firstMatch.tap()
        app.swipeUp()
        let engine = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Haas（Core ML）'")).firstMatch
        XCTAssertTrue(engine.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '認識の方式'")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '待機する時間'")).firstMatch.exists)
        shot("9-settings")
        app.staticTexts["ライセンス"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["HaasCoreML（Haas-ASR）"].waitForExistence(timeout: 5))
        shot("10-licenses")
        app.staticTexts["HaasCoreML（Haas-ASR）"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Apache License'")).firstMatch.waitForExistence(timeout: 5))
        shot("11-license-text")
    }

    /// 入力欄に入っている、読み上げ音声の文の数（前の試験の文字が残っていることがあるので、増えた分で確かめる）
    private var sentences: Int {
        (field.value as? String ?? "").components(separatedBy: "音声入力を使うと").count - 1
    }

    // キーボードの表示と Safari の入力欄は別プロセスで更新される。
    private func waitForInsertion(after before: Int) {
        let inserted = XCTNSPredicateExpectation(predicate: NSPredicate { object, _ in
            guard let value = (object as? XCUIElement)?.value as? String else { return false }
            return value.components(separatedBy: "音声入力を使うと").count - 1 > before
        }, object: field)
        let result = XCTWaiter.wait(for: [inserted], timeout: 4)
        if result != .completed { shot("missing-insertion") }
        XCTAssertEqual(sentences - before, 1)
    }

    private func waitLabel(_ e: XCUIElement, _ label: String, _ timeout: TimeInterval = 20) {
        let p = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", label), object: e)
        XCTAssertEqual(XCTWaiter.wait(for: [p], timeout: timeout), .completed, "「\(label)」にならない（今は \(e.label)）")
    }

    /// 本体を終了せずに入力先に移っても、録音と認識はキーボードで完結する。
    func testKeyboardWithAppInBackground() {
        app.launchEnvironment["OILVOICE_TEST_KEYBOARD"] = "1"
        launchApp()
        XCTAssertTrue(app.staticTexts["モデル取得済み"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["talk"].exists)
        shot("1-home")
        let main = openHostKeyboard()
        waitLabel(main, "話す")
        let before = sentences
        main.tap()
        waitLabel(main, "入力")
        sleep(3)
        XCTAssertTrue(host.staticTexts["recordingTime"].exists)
        shot("3-keyboard-listening")
        main.tap()
        waitLabel(main, "話す", 30)
        waitForInsertion(after: before)
        XCTAssertEqual(host.state, .runningForeground)
        XCTAssertNotEqual(app.state, .runningForeground)
        shot("4-keyboard-inserted")
    }

    /// 本体を終了しても Safari から移動しない。WebKit から WAV の音を流して実際に Haas で認識する。
    func testKeyboardDictatesWithoutOpeningApp() {
        app.launchEnvironment["OILVOICE_TEST_KEYBOARD"] = "1"
        launchApp()
        XCTAssertTrue(app.staticTexts["モデル取得済み"].waitForExistence(timeout: 10))
        app.terminate()
        let main = openHostKeyboard()
        waitLabel(main, "話す")
        let before = sentences
        main.tap()
        waitLabel(main, "入力")
        XCTAssertEqual(host.state, .runningForeground)
        XCTAssertEqual(app.state, .notRunning)
        sleep(3)
        shot("5-inline-recording")
        main.tap()
        waitLabel(main, "話す")
        waitForInsertion(after: before)
        shot("6-inline-inserted")

        main.tap()
        waitLabel(main, "入力")
        host.buttons["取り消し"].tap()
        waitLabel(main, "話す")
        XCTAssertEqual(sentences - before, 1)
        main.tap()
        waitLabel(main, "入力")
        // 再利用時に Safari の入力欄を変更せず、キーボード内で文字が伸びる。
        let preview = host.staticTexts.matching(NSPredicate(format: "label CONTAINS '音声入力'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 12))
        let first = preview.label
        let longer = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@ AND label CONTAINS '音声入力'", first), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [longer], timeout: 12), .completed)
        XCTAssertEqual(sentences - before, 1)
        XCTAssertEqual(app.state, .notRunning)
        shot("7-live-preview")
        main.tap()
        waitLabel(main, "話す")
        waitForInsertion(after: before + 1)
        XCTAssertEqual(app.state, .notRunning)
        XCTAssertEqual(host.state, .runningForeground)

        // 本体を開くのは、終了後に計測値を確認するためだけ。
        launchApp()
        app.swipeUp()
        app.staticTexts["設定"].firstMatch.tap()
        app.swipeUp()
        app.staticTexts["速さの記録"].firstMatch.tap()
        let reused = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'モデル再利用' AND label CONTAINS '途中表示 '")).firstMatch
        XCTAssertTrue(reused.waitForExistence(timeout: 5))
        let method = app.staticTexts.matching(NSPredicate(format: "label == 'ストリーミング' OR label == '区間ごとに認識'")).firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 5))
        shot("8-keyboard-speed")
    }

    /// 先読み中の開始、キーボードを閉じてからの再準備と端末内の速度判定の再利用。
    func testKeyboardPrewarm() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("シミュレータ用")
        #else
        for pass in 1...2 {
            app.launchEnvironment["OILVOICE_TEST_KEYBOARD"] = "1"
            launchApp()
            XCTAssertTrue(app.staticTexts["モデル取得済み"].waitForExistence(timeout: 10))
            app.terminate()
            let main = openHostKeyboard()
            waitLabel(main, "話す")
            if pass == 2 { sleep(3) }
            XCTAssertFalse(host.staticTexts["recordingTime"].exists)
            let before = sentences
            main.tap()
            waitLabel(main, "入力")
            sleep(4)
            main.tap()
            waitLabel(main, "話す", 40)
            waitForInsertion(after: before)
            launchApp()
            app.staticTexts["設定"].firstMatch.tap()
            app.swipeUp()
            app.staticTexts["速さの記録"].firstMatch.tap()
            let first = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '先読み' OR label BEGINSWITH 'モデル'")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            XCTAssertTrue(first.label.hasPrefix("先読み"), first.label)
            let details = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '読込'")).firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            print("prewarm", pass, first.label, details.label)
            if pass == 2 { XCTAssertTrue(details.label.contains("保存した判定を使用"), details.label) }
            shot("24-prewarm-\(pass)")
        }
        #endif
    }

    func testManualInput() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("シミュレータ用")
        #else
        launchApp()
        let noAccess = ProcessInfo.processInfo.environment["OILVOICE_NO_ACCESS"] == "1"
        if noAccess {
            XCUIDevice.shared.system.open(URL(string: ProcessInfo.processInfo.environment["OILVOICE_PAGE"]!)!)
            XCTAssertTrue(host.wait(for: .runningForeground, timeout: 15))
            XCTAssertTrue(field.waitForExistence(timeout: 15))
            field.tap()
            if !host.keyboards.firstMatch.waitForExistence(timeout: 4) { field.tap() }
            for _ in 0..<5 where !host.buttons["あ"].waitForExistence(timeout: 2) {
                for label in ["続ける", "Continue"] where host.buttons[label].exists { host.buttons[label].tap() }
                if host.buttons["次のキーボード"].exists {
                    host.buttons["次のキーボード"].press(forDuration: 1)
                    let item = host.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'OilVoice'")).firstMatch
                    if item.waitForExistence(timeout: 2) { item.tap() }
                }
            }
            XCTAssertFalse(host.buttons["main"].exists)
        } else {
            _ = openHostKeyboard()
            host.buttons["manualMode"].tap()
        }
        XCTAssertTrue(host.buttons["あ"].waitForExistence(timeout: 5))
        shot("19-manual")
        for key in ["あ", "濁・小", "が", "ABC", "q", "123", "8"] { host.buttons[key].firstMatch.tap() }
        XCTAssertTrue((field.value as? String ?? "").contains("あがq8"))
        host.buttons["voiceMode"].tap()
        if noAccess {
            XCTAssertTrue(host.buttons["手入力に戻る"].waitForExistence(timeout: 3))
            host.buttons["手入力に戻る"].tap()
        } else {
            XCTAssertTrue(host.buttons["main"].waitForExistence(timeout: 3))
        }
        #endif
    }

    func testPrivacyAndModels() {
        launchApp()
        app.swipeUp()
        app.staticTexts["設定"].firstMatch.tap()
        app.staticTexts["モデル管理"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["使用容量"].firstMatch.waitForExistence(timeout: 5))
        shot("20-models")
        if app.buttons["再取得"].exists {
            app.buttons["再取得"].tap()
            app.alerts.buttons["キャンセル"].tap()
            app.buttons["音声認識モデルを削除"].tap()
            app.alerts.buttons["キャンセル"].tap()
            XCTAssertTrue(app.buttons["再取得"].exists)
        }
        app.navigationBars.buttons.firstMatch.tap()
        app.staticTexts["プライバシーポリシー"].firstMatch.tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["プライバシーポリシー全文"].firstMatch.waitForExistence(timeout: 5))
        shot("21-privacy")
        app.navigationBars.buttons.firstMatch.tap()
        app.staticTexts["ヘルプ・お問い合わせ"].firstMatch.tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["メールで問い合わせる"].firstMatch.exists)
        XCTAssertTrue(app.buttons["GitHubで問い合わせる"].firstMatch.waitForExistence(timeout: 5))
    }

    /// 新規作成した検証専用シミュレータ上でのみ実行する。
    func testModelRecovery() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("シミュレータ用")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OILVOICE_DISPOSABLE"] == "1")
        launchApp()
        app.swipeUp()
        app.staticTexts["設定"].firstMatch.tap()
        app.staticTexts["モデル管理"].firstMatch.tap()
        let repair = app.buttons["再取得"]
        XCTAssertTrue(repair.waitForExistence(timeout: 5))
        repair.tap()
        app.alerts.buttons["再取得"].tap()
        let stop = app.buttons["cancelDownload"]
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        stop.tap()
        XCTAssertTrue(repair.waitForExistence(timeout: 15))
        repair.tap()
        app.alerts.buttons["再取得"].tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        XCTAssertTrue(repair.waitForExistence(timeout: 300))
        let errors = NSPredicate(format: "label BEGINSWITH 'モデルを' OR label BEGINSWITH 'モデルの検証' OR label BEGINSWITH '共有領域を'")
        XCTAssertFalse(app.staticTexts.matching(errors).firstMatch.exists)
        shot("22-restored")
        app.buttons["音声認識モデルを削除"].tap()
        app.alerts.buttons["削除"].tap()
        XCTAssertTrue(app.buttons["取得"].waitForExistence(timeout: 10))
        XCTAssertFalse(repair.exists)
        shot("23-removed")
        #endif
    }

    /// 実機でマイクと端末内認識を確認する。人が話す必要があるので明示時だけ実行する。
    func testRealMicrophone() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OILVOICE_REAL_MIC"] == nil)
        launchApp(feed: false)
        app.terminate()
        let main = openHostKeyboard()
        waitLabel(main, "話す")
        for _ in 0..<2 {
            let start = field.value as? String ?? ""
            main.tap()
            waitLabel(main, "入力", 100)
            sleep(8)
            main.tap()
            waitLabel(main, "話す", 30)
            XCTAssertNotEqual(field.value as? String, start)
            XCTAssertEqual(app.state, .notRunning)
            XCTAssertEqual(host.state, .runningForeground)
        }
    }
}
