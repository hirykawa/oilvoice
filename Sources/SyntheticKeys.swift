import CoreGraphics

/// 自分で送るキーイベント。HotkeyMonitor が拾い直さないように、すべてに印（syntheticMark）を付ける
enum SyntheticKeys {
    static let returnKey: CGKeyCode = 36
    static let deleteKey: CGKeyCode = 51

    static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = [], source: CGEventSource? = newSource()) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        send(e, flags: flags)
    }

    /// 押して離す
    static func press(_ code: CGKeyCode, flags: CGEventFlags = [], source: CGEventSource? = newSource()) {
        post(code, down: true, flags: flags, source: source)
        post(code, down: false, flags: flags, source: source)
    }

    /// ⌘ を押す → V → ⌘ を離す（⌘ のイベントがないと貼り付けを落とすアプリがある）
    static func paste() {
        let src = newSource()
        post(55, down: true, flags: .maskCommand, source: src)    // 左 ⌘
        post(9, down: true, flags: .maskCommand, source: src)     // V
        post(9, down: false, flags: .maskCommand, source: src)
        post(55, down: false, source: src)
    }

    /// 文字を載せたキーイベント（UTF-16 で 20 単位まで）を押して離す
    static func typeUnicode(_ units: [UniChar], source: CGEventSource?) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
            e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            send(e, flags: [])
        }
    }

    static func newSource() -> CGEventSource? { CGEventSource(stateID: .hidSystemState) }

    private static func send(_ e: CGEvent, flags: CGEventFlags) {
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMark)
        e.post(tap: .cgSessionEventTap)
    }
}
