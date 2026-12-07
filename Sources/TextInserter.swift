import AppKit
import ApplicationServices
import Carbon

/// 前面アプリの入力欄に文字を入れる（クリップボード経由で ⌘V、終わったら元に戻す）。
enum TextInserter {
    /// 音声入力を始めたときの入力欄に文字を入れる。
    /// フォーカスがそのままなら、いつもの方法（キー入力か ⌘V）で入れる。
    /// 別の画面に移っていたら：
    /// 1. 送信しないときは、アクセシビリティで入力欄に直接書き込む（画面を切り替えない）
    /// 2. だめなら、元の入力欄を一瞬前面に出して入れ、今いる場所にフォーカスを戻す
    /// 3. 入力欄が消えた・中身が変わった・別の操作スペースにあるときは、クリップボードに残す
    /// completion には、入ったか（false ならクリップボードに残した）を返す。メインスレッドで呼ぶ
    static func deliver(_ text: String, to target: InsertTarget?, method: InsertMethod, send: Bool,
                        completion: @escaping (Bool) -> Void) {
        func here(_ done: @escaping (Bool) -> Void) {
            if text.isEmpty {
                if send { SyntheticKeys.press(SyntheticKeys.returnKey) }
                done(true)
                return
            }
            switch method {
            case .type: type(text, thenPressReturn: send) { done(true) }
            case .paste: insert(text, thenPressReturn: send, completion: done)
            }
        }
        func giveUp(_ why: String) {
            DebugLog.log("deliver: \(why), left in clipboard")
            if !text.isEmpty { leaveInClipboard(text) }
            completion(false)
        }

        guard let target, !target.isFocused else { here(completion); return }
        DebugLog.log("deliver: focus moved from \(target.appName ?? "?") to "
                     + "\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        guard target.isRunning, target.elementIsAlive else { giveUp("target is gone"); return }
        guard target.windowIsSame else { giveUp("target window changed"); return }

        /// 2. 元の入力欄を前面に出して入れ、今いる場所に戻す
        func refocusAndInsert() {
            guard !target.isOffScreen else { giveUp("target is in another space"); return }
            let back = InsertTarget.capture()
            target.focus()
            waitUntil(Date().addingTimeInterval(0.6), { target.isFocused }) { ok in
                guard ok else { back?.focus(); giveUp("could not focus target"); return }
                DebugLog.log("deliver: refocused \(target.appName ?? "?")")
                // フォーカスが落ち着くのを少し待ってから入れる
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    here { landed in
                        // 送ったキー（Return を含む）が届き終わるまで待ってから戻す
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            back?.focus()
                            DebugLog.log("deliver: returned focus to \(back?.appName ?? "?")")
                            completion(landed)
                        }
                    }
                }
            }
        }

        // 1. 直接書き込む（送信するときは Return を押すのにフォーカスが要るので使わない）
        if !send, !text.isEmpty, let el = target.element, !target.isWebContent, let before = snapshot(el) {
            let r = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString)
            if r == .success {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if snapshot(el) != before {
                        DebugLog.log("deliver: ok (accessibility, in background)")
                        completion(true)
                    } else {
                        refocusAndInsert()
                    }
                }
                return
            }
            DebugLog.log("deliver: direct write failed (\(r.rawValue))")
        }
        refocusAndInsert()
    }

    private static func waitUntil(_ deadline: Date, _ cond: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        if cond() { then(true); return }
        if Date() >= deadline { then(false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { waitUntil(deadline, cond, then: then) }
    }

    private static func leaveInClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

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

        let target = AX.focusedElement()
        let before = target.flatMap(snapshot)
        DebugLog.log("insert: app \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"), "
                     + "role \(target.flatMap { AX.string($0, kAXRoleAttribute) } ?? "none"), "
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
            if thenPressReturn { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { SyntheticKeys.press(SyntheticKeys.returnKey) } }
            restoreClipboard()
            completion(true)
        }

        SyntheticKeys.paste()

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
    static func type(_ text: String, thenPressReturn: Bool, completion: @escaping () -> Void = {}) {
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
            let src = SyntheticKeys.newSource()
            for chunk in chunks(text) {
                if chunk == "\n" {
                    SyntheticKeys.press(SyntheticKeys.returnKey, flags: .maskShift, source: src)
                } else {
                    SyntheticKeys.typeUnicode(Array(chunk.utf16), source: src)
                }
                usleep(8_000)   // 速すぎると取りこぼすアプリがある
            }
            if thenPressReturn { usleep(80_000); SyntheticKeys.press(SyntheticKeys.returnKey, source: src) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if switched, let previous { TISSelectInputSource(previous) }
                DebugLog.log("type: done")
                completion()
            }
        }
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

    // MARK: - 入力欄の中身（入ったかの確認用）

    /// 入力欄の中身の指紋（文字数と、長すぎなければ中身そのもの）。読めなければ nil
    private struct Snapshot: Equatable {
        let count: Int?
        let value: String?
    }

    private static func snapshot(_ el: AXUIElement) -> Snapshot? {
        var n: CFTypeRef?
        let count = AXUIElementCopyAttributeValue(el, kAXNumberOfCharactersAttribute as CFString, &n) == .success
            ? (n as? NSNumber)?.intValue : nil
        var value = AX.string(el, kAXValueAttribute)
        if let v = value, v.utf16.count > 200_000 { value = nil }   // 大きな文書は文字数だけで見る
        guard count != nil || value != nil else { return nil }
        return Snapshot(count: count, value: value)
    }

    // MARK: - カーソル位置

    /// 入力中のカーソル（キャレット）の画面上の位置。AppKit 座標（左下原点）で返す。
    static func caretRect() -> NSRect? {
        AX.enableManualAccessibilityForFocusedApp()
        guard let element = AX.focusedElement() else { return nil }

        // 1) 選択範囲（キャレット）の位置
        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let rv = rangeValue {
            var bounds: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                          rv, &bounds) == .success, let b = bounds {
                var r = CGRect.zero
                if AXValueGetValue(b as! AXValue, .cgRect, &r), r.width >= 0, r.height > 0, r.origin.x > 0 || r.origin.y > 0 {
                    return AX.toAppKit(r)
                }
            }
        }
        // 2) 入力欄そのものの枠（長い入力欄は左上、短い入力欄は左下あたり）
        if let f = AX.frame(element), f.height > 0 {
            let y = f.height < 400 ? f.minY + f.height - 22 : f.minY + 8
            return AX.toAppKit(CGRect(x: f.minX + 8, y: y, width: 1, height: 20))
        }
        return nil
    }
}
