import AppKit
import ApplicationServices

/// アクセシビリティ（AXUIElement）の読み書きの小道具
enum AX {
    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let x = v,
              CFGetTypeID(x) == AXUIElementGetTypeID() else { return nil }
        return (x as! AXUIElement)
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func axValue(_ el: AXUIElement, _ attr: String) -> AXValue? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let x = v,
              CFGetTypeID(x) == AXValueGetTypeID() else { return nil }
        return (x as! AXValue)
    }

    static func point(_ el: AXUIElement, _ attr: String) -> CGPoint? {
        var p = CGPoint.zero
        guard let v = axValue(el, attr), AXValueGetValue(v, .cgPoint, &p) else { return nil }
        return p
    }

    static func size(_ el: AXUIElement, _ attr: String) -> CGSize? {
        var s = CGSize.zero
        guard let v = axValue(el, attr), AXValueGetValue(v, .cgSize, &s) else { return nil }
        return s
    }

    static func pid(_ el: AXUIElement) -> pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(el, &p) == .success ? p : nil
    }

    /// 今キーボードのフォーカスがある部品（どのアプリでも）
    static func focusedElement() -> AXUIElement? {
        element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
    }

    /// Chrome / Electron はこれを立てないとアクセシビリティ情報を出さない
    static func enableManualAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// フォーカスのあるアプリに enableManualAccessibility をかける
    static func enableManualAccessibilityForFocusedApp() {
        if let app = element(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute) { enableManualAccessibility(app) }
    }

    static func isSecureField(_ el: AXUIElement) -> Bool {
        string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
    }

    /// 位置と大きさ（アクセシビリティの座標：主画面の左上原点）
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = point(el, kAXPositionAttribute), let s = size(el, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// 同じ入力欄か。読むたびに別の参照を返すアプリがあるので、役割と位置・大きさが同じなら同じとみなす
    static func same(_ a: AXUIElement, _ b: AXUIElement) -> Bool {
        if CFEqual(a, b) { return true }
        guard pid(a) == pid(b), let ra = string(a, kAXRoleAttribute), ra == string(b, kAXRoleAttribute),
              let fa = frame(a), let fb = frame(b) else { return false }
        return fa == fb
    }

    /// アクセシビリティの座標（主画面の左上原点）→ AppKit（左下原点）
    static func toAppKit(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.origin.x, y: h - r.origin.y - r.height, width: r.width, height: r.height)
    }
}
