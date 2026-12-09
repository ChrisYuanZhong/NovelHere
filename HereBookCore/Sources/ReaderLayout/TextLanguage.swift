import Foundation

/// The language a chapter is set for (the system font's Chinese glyph forms and line
/// breaking, `TextStyle`). The book's own tag when it names a language; Chinese for the old
/// ways of writing it ("chi", "zho", and "cn", which is China's country code); and for a book
/// that declares none (every TXT book, an EPUB without `dc:language`) or a tag of no known
/// language, Chinese when the chapter's letters are mostly Han characters.
///
/// Where the tag leaves the script open (none, "zh", "chi", another Chinese language alone:
/// "yue", "lzh" ...), the chapter's characters decide
/// between simplified and traditional: PingFang SC and TC differ in their punctuation's place
/// in the em box, and in many glyphs.
enum TextLanguage {
    /// How much of the chapter is looked at: enough characters for a clear majority.
    static let sampleLength = 2_000

    static func resolved(declared: String?, text: String) -> String? {
        let tag = declared?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtags = tag.split(whereSeparator: { $0 == "-" || $0 == "_" })
        let primary = subtags.first.map { $0.lowercased() } ?? ""
        switch primary {
        case "zh" where subtags.count == 1, "chi", "zho":
            return chinese(in: text) ?? "zh-Hans"
        case "cn":
            return "zh-Hans"
        case "", "und":
            return inferred(from: text)
        case _ where subtags.count == 1 && TextStyle.isChinese(Locale.Language(identifier: primary)):
            // Another Chinese language (yue, lzh, wuu ...): its script as the chapter's
            // characters say, else the one it is most likely written in.
            guard let script = chinese(in: text)?.split(separator: "-").last else { return tag }
            return "\(primary)-\(script)"
        default:
            let code = Locale.Language(identifier: tag).languageCode
            return code?.isISOLanguage == true ? tag : inferred(from: text)
        }
    }

    /// Chinese, in the chapter's script, for a chapter of mostly Han characters; else nil.
    static func inferred(from text: String) -> String? {
        isChinese(text) ? chinese(in: text) ?? "zh-Hans" : nil
    }

    /// Han characters are at least half of the sample's letters, with too little kana or
    /// hangul for Japanese or Korean.
    static func isChinese(_ text: String) -> Bool {
        var han = 0
        var kanaOrHangul = 0
        var letters = 0
        for scalar in text.unicodeScalars.prefix(sampleLength) where scalar.properties.isAlphabetic {
            letters += 1
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: han += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F, 0x1100...0x11FF, 0xAC00...0xD7AF: kanaOrHangul += 1
            default: break
            }
        }
        return han > 0 && han * 2 >= letters && kanaOrHangul * 10 <= han
    }

    /// "zh-Hant" when the sample has more characters only traditional Chinese writes than
    /// characters only simplified Chinese writes, else "zh-Hans"; nil for a sample with
    /// neither.
    static func chinese(in text: String) -> String? {
        var simplified = 0
        var traditional = 0
        for scalar in text.unicodeScalars.prefix(sampleLength) {
            if simplifiedOnly.contains(scalar) {
                simplified += 1
            } else if traditionalOnly.contains(scalar) {
                traditional += 1
            }
        }
        guard simplified + traditional > 0 else { return nil }
        return traditional > simplified ? "zh-Hant" : "zh-Hans"
    }

    /// Common characters written differently in the two scripts, pair by pair.
    private static let simplifiedOnly = Set("们这说时来为个国学对会过还没么样经开发问长从关进现动机后实里两头见听觉书记让门语话".unicodeScalars)
    private static let traditionalOnly = Set("們這說時來為個國學對會過還沒麼樣經開發問長從關進現動機後實裡兩頭見聽覺書記讓門語話".unicodeScalars)
}
