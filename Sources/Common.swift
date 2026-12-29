import CryptoKit
import Foundation
#if os(macOS)
import AppKit
#endif

/// アプリの中で投げるエラー（そのまま画面やログに出せる文）
struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

#if os(macOS)
/// クリップボード
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static var string: String? { NSPasteboard.general.string(forType: .string) }
}

/// システム設定の「プライバシーとセキュリティ」の各ページ
enum PrivacySettings: String {
    case accessibility = "Privacy_Accessibility"
    case screenCapture = "Privacy_ScreenCapture"
    case fullDiskAccess = "Privacy_AllFiles"

    func open() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!)
    }
}

/// キーボードの仮想キーコード（CGKeyCode）
enum KeyCode {
    static let v: UInt16 = 9
    static let returnKey: UInt16 = 36
    static let space: UInt16 = 49
    static let delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let leftCommand: UInt16 = 55
    static let enter: UInt16 = 76
    /// F1〜F15
    static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113]
}
#endif

/// ファイルの SHA-256（16 進の小文字）。大きなファイルも少しずつ読む
func sha256Hex(of url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hasher = SHA256()
    while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

extension String {
    /// カンマ（、，を含む）などで区切った一覧。前後の空白を除き、空の項目は捨てる
    func listItems(separatedBy separators: Set<Character> = [",", "、", "，"]) -> [String] {
        split(whereSeparator: { separators.contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
