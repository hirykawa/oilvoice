import AppKit
import ApplicationServices

/// 音声入力を始めたときの入力先の様子。AI 整形に参考として渡し、同音異義語や表記の判断に使う。
struct InputContext {
    /// 前面アプリの名前（Slack、Xcode など）
    var appName: String?
    /// 入力欄のカーソルの直前の文（設定でオンのときだけ。パスワード欄では取らない）
    var textBefore: String?

    static let maxBefore = 300

    /// 前面アプリと入力欄から読む。メインスレッドで、パネルを出す前に呼ぶ
    static func capture(includeText: Bool) -> InputContext {
        var c = InputContext(appName: NSWorkspace.shared.frontmostApplication?.localizedName)
        if includeText { c.textBefore = textBeforeCaret() }
        return c
    }

    var isEmpty: Bool { (appName ?? "").isEmpty && (textBefore ?? "").isEmpty }

    private static func textBeforeCaret() -> String? {
        guard let element = AX.focusedElement(), !AX.isSecureField(element) else { return nil }

        guard let rv = AX.selectedRange(element) else { return nil }
        var sel = CFRange()
        guard AXValueGetValue(rv, .cfRange, &sel), sel.location > 0 else { return nil }
        // 長い文書でも全体を読まないように、カーソルの前だけを範囲で取る
        let start = max(0, sel.location - maxBefore)
        var want = CFRange(location: start, length: sel.location - start)
        guard let wantValue = AXValueCreate(.cfRange, &want) else { return nil }
        var str: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                      wantValue, &str) == .success, let s = str as? String {
            return trimmed(s)
        }
        // 範囲で取れないアプリは、短い入力欄のときだけ全体から切り出す
        guard let all = AX.string(element, kAXValueAttribute), all.utf16.count <= 20_000 else { return nil }
        let u = Array(all.utf16)
        guard sel.location <= u.count else { return nil }
        return trimmed(String(utf16CodeUnits: Array(u[start..<sel.location]), count: sel.location - start))
    }

    private static func trimmed(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
