import Foundation

/// 認識結果の中の「読み」を辞書の「表記」に置き換える（認識側の語彙ブーストで拾えなかった分の保険）。
///
/// 単純な文字列置換だと、関係ない語の一部まで書き換えてしまう（「AI=あい」で「しあい」→「しAI」）。
/// そこで、読みの文字の種類ごとに「語の切れ目」に当たるときだけ置き換える。
/// - 英数字の読み：前後が英数字でない
/// - カタカナの読み：前後がカタカナ（長音「ー」を含む）でない
/// - ひらがなの読み：3 文字以上で、直前がひらがなでない（直後は助詞が続くことが多いので見ない）
/// - 漢字を含む読み：前後が漢字でない
/// また、すでに表記どおりに書かれている箇所の中は置き換えない
/// （「オイルボイス株式会社=オイルボイス」で「オイルボイス株式会社株式会社」にならないように）。
enum DictionaryMatcher {
    enum Script { case latin, katakana, hiragana, kanji, other }

    static func script(_ c: Character) -> Script {
        guard let u = c.unicodeScalars.first else { return .other }
        switch u.value {
        case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .katakana  // ー（U+30FC）も含む
        case 0x3041...0x309F: return .hiragana
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x3005: return .kanji  // 々 も漢字扱い
        default:
            if c.isLetter || c.isNumber {
                // 全角英数字も英数字として扱う
                return (u.value < 0x2000 || (0xFF10...0xFF5A).contains(u.value)) ? .latin : .other
            }
            return .other
        }
    }

    /// 読み全体の種類（いちばん「強い」もの：漢字 > カタカナ > ひらがな > 英数字）
    static func readingScript(_ r: String) -> Script {
        let ss = Set(r.map(script))
        if ss.contains(.kanji) { return .kanji }
        if ss.contains(.katakana) { return .katakana }
        if ss.contains(.hiragana) { return .hiragana }
        if ss.contains(.latin) { return .latin }
        return .other
    }

    static func apply(_ text: String, _ dict: [DictionaryEntry]) -> String {
        // 長い読みから置き換える（短い読みが長い読みの一部を先に食わないように）
        var pairs: [(reading: String, written: String)] = []
        for e in dict where !e.written.isEmpty {
            for r in e.readingList where r != e.written { pairs.append((r, e.written)) }
        }
        pairs.sort { $0.reading.count > $1.reading.count }
        var t = text
        for p in pairs { t = replace(t, reading: p.reading, written: p.written) }
        return t
    }

    static func replace(_ text: String, reading: String, written: String) -> String {
        let kind = readingScript(reading)
        if kind == .hiragana && reading.count < 3 { return text }
        let opts: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
        // すでに表記どおり（完全一致）に書かれている範囲
        var protected: [Range<String.Index>] = []
        var from = text.startIndex
        while let r = text.range(of: written, range: from..<text.endIndex) {
            protected.append(r)
            from = r.upperBound
        }
        var out = ""
        var cursor = text.startIndex
        from = text.startIndex
        while let r = text.range(of: reading, options: opts, range: from..<text.endIndex) {
            let inside = protected.contains { $0.overlaps(r) }
            if !inside && isBoundary(text, r, kind) {
                out += text[cursor..<r.lowerBound]
                out += written
                cursor = r.upperBound
                from = r.upperBound
            } else {
                from = text.index(after: r.lowerBound)
            }
        }
        out += text[cursor...]
        return out
    }

    private static func isBoundary(_ text: String, _ r: Range<String.Index>, _ kind: Script) -> Bool {
        let before: Character? = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : nil
        let after: Character? = r.upperBound < text.endIndex ? text[r.upperBound] : nil
        func same(_ c: Character?) -> Bool { c.map { script($0) == kind } ?? false }
        switch kind {
        case .hiragana: return !same(before)
        case .other: return true
        default: return !same(before) && !same(after)
        }
    }
}
