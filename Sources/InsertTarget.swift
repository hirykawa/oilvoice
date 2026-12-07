import AppKit
import ApplicationServices

/// 音声入力を始めたときの入力先（アプリ・入力欄・ウインドウ）。
/// 話している間に別の画面に移っても、ここに文字を入れる。
struct InsertTarget {
    let pid: pid_t
    let appName: String?
    let app: AXUIElement
    /// 入力欄（取れないアプリもある）
    let element: AXUIElement?
    let window: AXUIElement?
    /// チャンネルの切り替えなど、同じ入力欄の使い回しを見分けるため
    let windowTitle: String?

    /// 前面アプリと入力欄を読む。メインスレッドで、パネルを出す前に呼ぶ
    static func capture() -> InsertTarget? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AX.enableManualAccessibility(app)
        var element = AX.element(app, kAXFocusedUIElementAttribute)
        if let el = element, AX.pid(el) != pid { element = nil }
        let window = element.flatMap { AX.element($0, kAXWindowAttribute) } ?? AX.element(app, kAXFocusedWindowAttribute)
        return InsertTarget(pid: pid, appName: front.localizedName, app: app, element: element,
                            window: window, windowTitle: window.flatMap { AX.string($0, kAXTitleAttribute) })
    }

    /// フォーカスがまだここにあるか
    var isFocused: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        guard let element else { return true }
        guard let now = AX.element(app, kAXFocusedUIElementAttribute) else { return false }
        return AX.same(now, element)
    }

    var isRunning: Bool {
        guard let a = NSRunningApplication(processIdentifier: pid) else { return false }
        return !a.isTerminated
    }

    /// ウインドウが閉じられたり、中身（チャンネルなど）が変わっていないか
    var windowIsSame: Bool {
        guard let window else { return true }
        var v: CFTypeRef?
        let r = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &v)
        if r == .invalidUIElement { return false }
        guard let windowTitle, r == .success, let now = v as? String else { return true }
        return now == windowTitle
    }

    /// 入力欄がまだ使えるか（消えていないか）
    var elementIsAlive: Bool {
        guard let element else { return true }
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &v) != .invalidUIElement
    }

    /// 前面に出すと画面が切り替わる（フルスクリーン・別の操作スペース・しまってある）か
    var isOffScreen: Bool {
        if let window {
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &v) == .success, (v as? Bool) == true { return true }
            if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &v) == .success, (v as? Bool) == true { return true }
        }
        // 今の操作スペースに、このアプリの普通のウインドウが一つも見えていなければ別の場所にある
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return !list.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }

    /// Web ページの中の入力欄か（直接書き込むと、見た目だけ変わってページ側が気づかないことがある）
    var isWebContent: Bool {
        guard let element else { return false }
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success, let list = names as? [String] else { return false }
        return list.contains("AXDOMClassList") || list.contains("AXDOMIdentifier")
    }

    /// このアプリ・ウインドウ・入力欄を前面に出してフォーカスする
    func focus() {
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        if let element { AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
    }
}
