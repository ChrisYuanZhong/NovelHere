import CoreModel
import CryptoKit
import Foundation

/// The cover NovelHere draws for a book that has none of its own (PLAN decision 117), as Apple
/// Books does: the title and the author on a panel of one color. The color comes from the
/// title and the author alone, so a book keeps it through Replace and a re-import.
/// `GeneratedCoverLayout` sets it in a box and draws it; `BookCoverView` shows it in the app,
/// and Now Playing and the App Intents get the same drawing as a picture.
nonisolated struct GeneratedCover: Hashable, Sendable {
    /// The title as drawn: white space, line breaks included, folded to single spaces and
    /// trimmed; past `longestTitle`, shortened.
    let title: String
    /// The author as drawn, folded the same way (past `longestAuthor`, shortened); nil when
    /// the book names none.
    let author: String?

    init(title: String, author: String?) {
        self.title = Self.folded(title, longest: Self.longestTitle)
        let author = Self.folded(author ?? "", longest: Self.longestAuthor)
        self.author = author.isEmpty ? nil : author
    }

    /// The longest title and author a cover sets, in UTF-16 units (what setting them costs
    /// grows with): more than the smallest type shows (about 20 lines of 25 characters for a
    /// title, 2 of 35 for an author), so a title or an author that is longer, as a file's
    /// may be, is shortened first, after a word, with an ellipsis. A cover then never costs
    /// more than a few milliseconds to set, whatever the file says.
    static let longestTitle = 600
    static let longestAuthor = 200

    /// The panel's color.
    var color: ReaderColor { Self.palette[paletteIndex] }

    /// The color's place in `palette`: a stable hash (SHA-256, the same on every launch,
    /// device and OS version, unlike `Hasher`) of `identity`.
    var paletteIndex: Int {
        let digest = SHA256.hash(data: Data(identity.utf8))
        let value = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Int(value % UInt64(Self.palette.count))
    }

    /// What the color is chosen from: the title and the author with Unicode compatibility
    /// forms and case folded (NFKC, lowercased), so the same book read from another file
    /// (full-width letters, another case) keeps its color. The unit separator keeps "AB" by
    /// "C" apart from "A" by "BC".
    var identity: String {
        func fold(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased() }
        return fold(title) + "\u{1F}" + fold(author ?? "")
    }

    /// The type the cover is set in, decided by the title: a title with Chinese, Japanese or
    /// Korean characters is set in the system font, whose fallback for them is PingFang (or
    /// Hiragino Sans, Apple SD Gothic Neo); any other in the system font's serif design (New
    /// York). Both are always on the device: no font is ever downloaded for a cover.
    var face: Face {
        title.unicodeScalars.contains(where: Self.isCJK) ? .sans : .serif
    }

    enum Face: Sendable {
        case serif
        case sans
    }

    /// Muted, print-like colors, far apart in hue. Each keeps `ink` above WCAG AA's 4.5:1
    /// for text (olive, the lowest, about 4.9:1; `GeneratedCoverTests`). They are the same in
    /// light and dark mode: a cover is an object, not part of the interface.
    static let palette: [ReaderColor] = [
        ReaderColor(hex: 0x7A2E3A),  // burgundy
        ReaderColor(hex: 0x9C3E28),  // rust
        ReaderColor(hex: 0x7C5C26),  // ochre
        ReaderColor(hex: 0x56704A),  // olive
        ReaderColor(hex: 0x28523C),  // forest
        ReaderColor(hex: 0x3A6058),  // pine
        ReaderColor(hex: 0x1C404E),  // deep teal
        ReaderColor(hex: 0x26547C),  // blue
        ReaderColor(hex: 0x464E6E),  // slate
        ReaderColor(hex: 0x5C3A60),  // plum
        ReaderColor(hex: 0x5C4E34),  // brown
        ReaderColor(hex: 0x343A40),  // charcoal
    ]

    /// The title, the author, the rule and the frame: a warm paper white.
    static let ink = ReaderColor(hex: 0xF7F2E6)

    /// A Chinese, Japanese or Korean character, or their punctuation: a cover sets such a
    /// title in the system font, and a line may break on either side of one.
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isIdeographic { return true }
        switch scalar.value {
        case 0x1100...0x11FF,  // Hangul Jamo
            0x2E80...0x2FDF,  // CJK and Kangxi radicals
            0x3000...0x303F,  // CJK symbols and punctuation
            0x3040...0x30FF,  // Hiragana, Katakana
            0x3100...0x312F,  // Bopomofo
            0x3130...0x318F,  // Hangul compatibility Jamo
            0x31F0...0x31FF,  // Katakana phonetic extensions
            0xAC00...0xD7AF,  // Hangul syllables
            0xFF00...0xFFEF:  // Half-width and full-width forms
            return true
        default:
            return false
        }
    }

    /// `text` with its white space folded to single spaces and trimmed. When that is longer
    /// than `longest` UTF-16 units: cut there (after the last word if one ends in the last 30
    /// characters) and ended with an ellipsis. Reads no further than the cut.
    static func folded(_ text: String, longest: Int) -> String {
        let ellipsis: Character = "\u{2026}"
        var folded = ""
        var units = 0
        var space = false
        for character in text {
            if character.isWhitespace {
                space = !folded.isEmpty
                continue
            }
            let added = (space ? 1 : 0) + character.utf16.count
            if units + added > longest {
                // A space here: the text ends at a word already.
                if !space, let last = folded.suffix(30).lastIndex(of: " ") {
                    folded = String(folded[..<last])
                }
                folded.append(ellipsis)
                return folded
            }
            if space {
                folded.append(" ")
                space = false
            }
            folded.append(character)
            units += added
        }
        return folded
    }
}
