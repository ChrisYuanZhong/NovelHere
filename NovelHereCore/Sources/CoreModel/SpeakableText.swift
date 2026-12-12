/// Whether text has anything a voice can say. The one definition used both by the text
/// rules that skip a sentence (PLAN 6.10) and by the provider's "never send a piece with no
/// letters or digits" check (PLAN 5.3), so a sentence the planner keeps is never refused.
///
/// FROZEN: the TTS text of a sentence, and with it the hash that validates stored audio,
/// depends on this table. It lists code points explicitly instead of using Foundation / ICU
/// character classes, which follow the Unicode version of the running OS.
public enum SpeakableText {
    public static func hasSpeakableContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { isSpeakable($0.value) }
    }

    public static func isSpeakable(_ scalar: Unicode.Scalar) -> Bool {
        isSpeakable(scalar.value)
    }

    /// False for whitespace, punctuation, symbols, emoji, private-use and format characters:
    /// everything a voice has nothing to say for. Letters, digits and ideographs are speakable.
    public static func isSpeakable(_ value: UInt32) -> Bool {
        switch value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
            true
        case 0x00...0x7F,                                   // ASCII controls, punctuation, symbols
             0x80...0xA9, 0xAB...0xB1, 0xB4, 0xB6...0xB8,   // C1, Latin-1 punctuation and symbols
             0xBB, 0xBF, 0xD7, 0xF7,
             0x02B0...0x036F,                               // modifier letters, combining marks
             0x1680,
             0x2000...0x206F,                               // general punctuation
             0x20A0...0x20FF,                               // currency, combining marks for symbols
             0x2190...0x245F,                               // arrows, operators, technical, OCR
             0x2500...0x2BFF,                               // box drawing ... symbols and arrows
             0x2E00...0x2E7F,                               // supplemental punctuation
             0x3000...0x3004, 0x3008...0x3020,              // CJK symbols and punctuation
             0x302A...0x3030, 0x3036, 0x3037, 0x303D...0x303F,
             0x30FB,                                        // katakana middle dot
             0xE000...0xF8FF,                               // private use
             0xFE00...0xFE6F,                               // variation selectors, CJK compatibility forms
             0xFEFF, 0xFFF9...0xFFFF,                       // specials; U+FFFE/FFFF are not XML characters
             0xFF00...0xFF0F, 0xFF1A...0xFF20,              // full-width punctuation
             0xFF3B...0xFF40, 0xFF5B...0xFF65,
             0xFFE0...0xFFEE,                               // full-width symbols
             0x1F000...0x1FAFF,                             // emoji and pictographs
             0xE0000...0xE0FFF,                             // tags, variation selectors supplement
             0xF0000...0x10FFFF:                            // private-use planes
            false
        default:
            true
        }
    }
}
