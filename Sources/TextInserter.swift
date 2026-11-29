import AppKit
import ApplicationServices
import Carbon

/// 前面アプリの入力欄に文字を入れる（クリップボード経由で ⌘V、終わったら元に戻す）。
enum TextInserter {
    /// 入力欄に文字を入れる。
    /// 1. クリップボード経由で ⌘V（⌘ の押し下げ・離しも送る。⌘ のイベントがないと貼り付けを落とすアプリがある）
    /// 2. アクセシビリティで入力欄の中身が読めるときは、変わったかを確かめる。1.5 秒たっても変わらなければ、
    ///    アクセシビリティで直接書き込む
    /// 3. それでも入らなければ、文字をクリップボードに残す（元に戻さない。⌘V で貼り付けられるように）
    /// 中身が読めない入力欄では確かめようがないので、⌘V を送って成功とみなす。
    static func insert(_ text: String, thenPressReturn: Bool, completion: @escaping (Bool) -> Void = { _ in }) {
        let pb = NSPasteboard.general
        // 元のクリップボードを退避
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let v = item.data(forType: t) { d[t] = v } }
            return d
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        // クリップボード履歴アプリに残さないための印
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let changeCount = pb.changeCount

        let target = focusedElement()
        let before = target.flatMap(snapshot)
        DebugLog.log("insert: app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"), "
                     + "role \(target.flatMap { string($0, kAXRoleAttribute) } ?? "none"), "
                     + "readable \(before != nil), secureInput \(IsSecureEventInputEnabled())")

        /// 貼り付け終わったら元のクリップボードに戻す（遅いアプリが読み終えるまで待つ）
        func restoreClipboard() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                guard pb.changeCount == changeCount else { return }  // その間に誰かがコピーしたら触らない
                pb.clearContents()
                let items = saved.map { d -> NSPasteboardItem in
                    let it = NSPasteboardItem()
                    for (t, v) in d { it.setData(v, forType: t) }
                    return it
                }
                if !items.isEmpty { pb.writeObjects(items) }
            }
        }
        func succeed(_ how: String) {
            DebugLog.log("insert: ok (\(how))")
            if thenPressReturn { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { postKey(36, flags: []) } }
            restoreClipboard()
            completion(true)
        }

        postPaste()

        // 中身が読めない入力欄：確かめられないので、送ったことで成功とする
        guard let target, let before else { succeed("unverified"); return }

        // 中身が変わるまで待つ
        func poll(_ deadline: Date, then: @escaping () -> Void) {
            if snapshot(target) != before { succeed("paste"); return }
            if Date() >= deadline { then(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(deadline, then: then) }
        }
        poll(Date().addingTimeInterval(1.5)) {
            // ⌘V が届かなかった：アクセシビリティで直接書き込む
            let r = AXUIElementSetAttributeValue(target, kAXSelectedTextAttribute as CFString, text as CFString)
            DebugLog.log("insert: paste did not land, writing through accessibility (\(r.rawValue))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if snapshot(target) != before { succeed("accessibility"); return }
                // どちらも入らなかった：文字はクリップボードに残す（元に戻さない）
                DebugLog.log("insert: failed, left in clipboard")
                completion(false)
            }
        }
    }

    // MARK: - キー入力で打ち込む

    private static let typingQueue = DispatchQueue(label: "oilvoice.type", qos: .userInteractive)

    /// 文字を載せたキーイベントで打ち込む（クリップボードを使わない）。
    /// 日本語入力がオンだと、送った文字が変換前の文字として扱われるので、打ち込む間だけ英字の入力ソースに切り替えて、終わったら戻す。
    /// 改行は Shift+Return で送る（チャットアプリで Return だと送信されてしまうため）。
    static func type(_ text: String, thenPressReturn: Bool) {
        let previous = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        var switched = false
        if let cur = previous, !isASCIICapable(cur),
           let ascii = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() {
            switched = TISSelectInputSource(ascii) == noErr
        }
        DebugLog.log("type: app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"), \(text.count) chars, "
                     + "input source switched \(switched), secureInput \(IsSecureEventInputEnabled())")
        // 入力ソースの切り替えが効くのを少し待ってから打つ
        typingQueue.asyncAfter(deadline: .now() + (switched ? 0.05 : 0)) {
            let src = CGEventSource(stateID: .hidSystemState)
            for chunk in chunks(text) {
                if chunk == "\n" {
                    post(src, 36, true, .maskShift); post(src, 36, false, .maskShift)
                } else {
                    let units = Array(chunk.utf16)
                    for down in [true, false] {
                        guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                        e.flags = []
                        e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                        e.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMark)
                        e.post(tap: .cgSessionEventTap)
                    }
                }
                usleep(8_000)   // 速すぎると取りこぼすアプリがある
            }
            if thenPressReturn { usleep(80_000); post(src, 36, true, []); post(src, 36, false, []) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if switched, let previous { TISSelectInputSource(previous) }
                DebugLog.log("type: done")
            }
        }
    }

    private static func post(_ src: CGEventSource?, _ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMark)
        e.post(tap: .cgSessionEventTap)
    }

    /// 1 回のキーイベントに載せられるのは UTF-16 で 20 単位まで。文字（書記素）の途中では切らない。改行は単独にする
    static func chunks(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in text.replacingOccurrences(of: "\r\n", with: "\n") {
            if ch == "\n" || ch == "\r" {
                if !cur.isEmpty { out.append(cur); cur = "" }
                out.append("\n")
                continue
            }
            if cur.utf16.count + String(ch).utf16.count > 20 { out.append(cur); cur = "" }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func isASCIICapable(_ source: TISInputSource) -> Bool {
        guard let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return true }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue())
    }

    /// ⌘ を押す → V → ⌘ を離す
    private static func postPaste() {
        let src = CGEventSource(stateID: .hidSystemState)
        func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMark)
            e.post(tap: .cgSessionEventTap)
        }
        post(55, true, .maskCommand)   // 左 ⌘
        post(9, true, .maskCommand)    // V
        post(9, false, .maskCommand)
        post(55, false, [])
    }

    static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticMark)
            e.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - 入力欄の中身（入ったかの確認用）

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return nil }
        return (el as! AXUIElement)
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    /// 入力欄の中身の指紋（文字数と、長すぎなければ中身そのもの）。読めなければ nil
    private struct Snapshot: Equatable {
        let count: Int?
        let value: String?
    }

    private static func snapshot(_ el: AXUIElement) -> Snapshot? {
        var n: CFTypeRef?
        let count = AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &n) == .success
            ? (n as? NSNumber)?.intValue : nil
        var value = string(el, kAXValueAttribute)
        if let v = value, v.utf16.count > 200_000 { value = nil }   // 大きな文書は文字数だけで見る
        guard count != nil || value != nil else { return nil }
        return Snapshot(count: count, value: value)
    }

    // MARK: - カーソル位置

    /// 入力中のカーソル（キャレット）の画面上の位置。AppKit 座標（左下原点）で返す。
    static func caretRect() -> NSRect? {
        let system = AXUIElementCreateSystemWide()
        var focusedApp: CFTypeRef?
        if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &focusedApp) == .success,
           let app = focusedApp {
            // Chrome / Electron はこれを立てないとアクセシビリティ情報を出さない
            AXUIElementSetAttributeValue(app as! AXUIElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused else { return nil }
        let element = el as! AXUIElement

        // 1) 選択範囲（キャレット）の位置
        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let rv = rangeValue {
            var bounds: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                          rv, &bounds) == .success, let b = bounds {
                var r = CGRect.zero
                if AXValueGetValue(b as! AXValue, .cgRect, &r), r.width >= 0, r.height > 0, r.origin.x > 0 || r.origin.y > 0 {
                    return flip(r)
                }
            }
        }
        // 2) 入力欄そのものの枠
        var posV: CFTypeRef?, sizeV: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posV) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeV) == .success,
           let pv = posV, let sv = sizeV {
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &p)
            AXValueGetValue(sv as! AXValue, .cgSize, &s)
            if s.height > 0, s.height < 400 {
                // 入力欄の左下あたり
                return flip(CGRect(x: p.x + 8, y: p.y + s.height - 22, width: 1, height: 20))
            }
            if s.height >= 400 {
                return flip(CGRect(x: p.x + 8, y: p.y + 8, width: 1, height: 20))
            }
        }
        return nil
    }

    /// アクセシビリティの座標（主画面の左上原点）→ AppKit（左下原点）
    private static func flip(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.origin.x, y: h - r.origin.y - r.height, width: r.width, height: r.height)
    }
}
