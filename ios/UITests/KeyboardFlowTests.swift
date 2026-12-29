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

    private func launchApp() {
        app.launchEnvironment["OILVOICE_FEED"] = ProcessInfo.processInfo.environment["OILVOICE_FEED"]
        app.launch()
    }

    /// Safari のアドレス欄を開き、OilVoice キーボードに切り替える
    private func openHostKeyboard() -> XCUIElement {
        host.activate()
        let bar = host.textFields.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15))
        bar.tap()
        let main = host.buttons["main"]
        for _ in 0..<6 where !main.waitForExistence(timeout: 2) {
            for label in ["続ける", "Continue"] where host.buttons[label].exists { host.buttons[label].tap() }
            for label in ["次のキーボード", "Next keyboard"] where host.buttons[label].exists { host.buttons[label].tap(); break }
        }
        XCTAssertTrue(main.waitForExistence(timeout: 3), "OilVoice キーボードに切り替えられない")
        return main
    }

    /// 入力欄に入っている、読み上げ音声の文の数（前の試験の文字が残っていることがあるので、増えた分で確かめる）
    private var sentences: Int {
        (host.textFields.firstMatch.value as? String ?? "").components(separatedBy: "音声入力を使うと").count - 1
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
        let value = host.textFields.firstMatch.value as? String ?? ""
        print("INSERTED: \(value)")
        XCTAssertEqual(sentences - before, 2, "2 回分の文が入っていない: \(value)")

        // 取り消すと、何も入らずに待機へ戻る
        main.tap()
        waitLabel(main, "入力")
        host.buttons["取り消し"].tap()
        waitLabel(main, "話す")
        XCTAssertEqual(host.textFields.firstMatch.value as? String, value)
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
        let value = host.textFields.firstMatch.value as? String ?? ""
        print("INSERTED: \(value)")
        XCTAssertEqual(sentences - before, 1, value)
    }
}
