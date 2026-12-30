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
        app.launchArguments = ["-engine", env["OILVOICE_ENGINE"] ?? "coreML"]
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
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == ''"), object: app.buttons["talk"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 900), .completed)
        shot("0-ready")
    }

    /// ライセンスの一覧と本文が出る
    func testLicenses() {
        launchApp()
        app.swipeUp()
        app.staticTexts["設定"].firstMatch.tap()
        app.swipeUp()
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

    private func waitLabel(_ e: XCUIElement, _ label: String, _ timeout: TimeInterval = 20) {
        let p = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", label), object: e)
        XCTAssertEqual(XCTWaiter.wait(for: [p], timeout: timeout), .completed, "「\(label)」にならない（今は \(e.label)）")
    }

    /// 待機中：アプリを切り替えずに、キーボードだけで話して入力できる
    func testDictateFromKeyboardWhileStandingBy() {
        launchApp()
        shot("1-home")
        app.buttons["talk"].tap()
        XCTAssertTrue(app.buttons["話し終える"].waitForExistence(timeout: 10))
        sleep(3)
        app.buttons["talk"].tap()
        XCTAssertTrue(app.buttons["待機を終える（マイクを閉じる）"].waitForExistence(timeout: 30))

        let main = openHostKeyboard()
        waitLabel(main, "この文を入力")     // アプリで話した文が残っている
        shot("2-keyboard-pending")
        let before = sentences
        main.tap()
        waitLabel(main, "話す")
        main.tap()
        waitLabel(main, "入力")
        sleep(6)
        shot("3-keyboard-listening")
        XCTAssertEqual(host.state, .runningForeground)
        main.tap()
        waitLabel(main, "話す", 30)
        shot("4-keyboard-inserted")
        let value = field.value as? String ?? ""
        print("INSERTED: \(value)")
        XCTAssertEqual(sentences - before, 2, "2 回分の文が入っていない: \(value)")

        // 取り消すと、何も入らずに待機へ戻る
        main.tap()
        waitLabel(main, "入力")
        host.buttons["取り消し"].tap()
        waitLabel(main, "話す")
        XCTAssertEqual(field.value as? String, value)
    }

    /// 待機していないとき：「話す」で OilVoice が開いて話し始め、戻って入力できる
    func testKeyboardOpensAppWhenOff() {
        launchApp()          // 起動すると待機していない状態に戻る
        let main = openHostKeyboard()
        waitLabel(main, "話す")
        shot("5-keyboard-off")
        let before = sentences
        main.tap()
        for label in ["開く", "Open"] {
            let b = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons[label]
            if b.waitForExistence(timeout: 2) { b.tap() }
        }
        XCTAssertTrue(app.staticTexts["聞いています"].waitForExistence(timeout: 15), "キーボードから OilVoice が開かない")
        shot("6-return-guide")
        sleep(3)
        host.activate()
        waitLabel(main, "入力")
        shot("7-back")
        main.tap()
        waitLabel(main, "話す", 30)
        let value = field.value as? String ?? ""
        print("INSERTED: \(value)")
        XCTAssertEqual(sentences - before, 1, value)
    }

    /// 実際のマイクで、キーボードから起動 → 左上の「◀」で戻る → 入力 → 待機中にもう一度、を確かめる。
    /// 人が話すか音を流す必要があるので、ふだんは飛ばす（TEST_RUNNER_OILVOICE_REAL_MIC=1 で行う）
    func testRealMicrophone() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["OILVOICE_REAL_MIC"] == nil)
        launchApp(feed: false)
        let main = openHostKeyboard()
        waitLabel(main, "話す")
        let start = field.value as? String ?? ""
        main.tap()
        XCTAssertTrue(app.staticTexts["聞いています"].waitForExistence(timeout: 15))
        shot("8-mic-guide")
        let back = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["breadcrumb"]
        XCTAssertTrue(back.waitForExistence(timeout: 5), "左上の「◀」がない")
        back.tap()
        XCTAssertTrue(host.wait(for: .runningForeground, timeout: 5), "元のアプリに戻らない")
        waitLabel(main, "入力")
        sleep(12)
        shot("9-mic-listening")
        main.tap()
        waitLabel(main, "話す", 30)
        let first = field.value as? String ?? ""
        print("INSERTED: \(first)")
        XCTAssertNotEqual(first, start, "1 回目が入っていない")

        main.tap()
        waitLabel(main, "入力")
        sleep(12)
        main.tap()
        waitLabel(main, "話す", 30)
        shot("9-mic-second")
        let second = field.value as? String ?? ""
        print("INSERTED: \(second)")
        XCTAssertNotEqual(second, first, "2 回目が入っていない")
    }
}
