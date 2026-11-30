import Foundation

/// Estimates what Azure bills for a request: every character sent except the `<speak>` and
/// `<voice>` tags themselves, with each Chinese, Japanese or Korean character counted twice.
public enum BillableCounter {
    /// The count for the request `SSMLBuilder` would send for `text`: the escaped text as sent
    /// plus any express-as / lang / prosody markup (a rate adds 31, a speaking language 30).
    ///
    /// Whether Azure also counts full-width punctuation twice is not documented; the default
    /// assumes it does, so the estimate errs high.
    public static func count(
        text: String, config: AzureVoiceConfig, fullWidthPunctuationCountsDouble: Bool = true
    ) -> Int {
        count(
            voiceContent: SSMLBuilder.voiceContent(for: text, config: config),
            fullWidthPunctuationCountsDouble: fullWidthPunctuationCountsDouble
        )
    }

    /// Counts a ready-made string: one per Unicode scalar, two for wide ones.
    public static func count(voiceContent: String, fullWidthPunctuationCountsDouble: Bool = true) -> Int {
        voiceContent.unicodeScalars.reduce(0) { total, scalar in
            let double = isCJKLetter(scalar) || (fullWidthPunctuationCountsDouble && isFullWidthPunctuation(scalar))
            return total + (double ? 2 : 1)
        }
    }

    /// Han ideographs, kana, bopomofo and hangul.
    static func isCJKLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FDF,           // CJK and Kangxi radicals
             0x3005...0x3007,           // 々 〆 〇
             0x3021...0x3029, 0x3038...0x303B,
             0x3041...0x3096, 0x309D...0x309F,   // hiragana
             0x30A1...0x30FA, 0x30FC...0x30FF,   // katakana
             0x3105...0x312F, 0x31A0...0x31BF,   // bopomofo
             0x31F0...0x31FF,           // katakana phonetic extensions
             0x3400...0x4DBF, 0x4E00...0x9FFF,   // unified ideographs
             0xF900...0xFAFF,           // compatibility ideographs
             0xFF66...0xFF9F,           // half-width katakana
             0x1B000...0x1B16F,         // kana supplement and extensions
             0x20000...0x3FFFF,         // ideographic planes
             0x1100...0x11FF, 0x3131...0x318E, 0xA960...0xA97F,   // hangul jamo
             0xAC00...0xD7A3, 0xD7B0...0xD7FF,   // hangul syllables and extended jamo
             0xFFA0...0xFFDC:           // half-width hangul
            true
        default:
            false
        }
    }

    /// East Asian wide and full-width punctuation and symbols: U+3000-303F, vertical and
    /// compatibility forms, and the full-width forms block. General punctuation that Chinese
    /// text shares with Latin text (curly quotes, the ellipsis, the em dash) counts once.
    static func isFullWidthPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        if isCJKLetter(scalar) { return false }
        switch scalar.value {
        case 0x3000...0x303F, 0x3099...0x30A0, 0x30FB,
             0xFE10...0xFE1F, 0xFE30...0xFE4F,
             0xFF01...0xFF65, 0xFFE0...0xFFE6:
            return true
        default:
            return false
        }
    }
}
