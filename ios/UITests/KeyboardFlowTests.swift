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
