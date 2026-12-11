import CoreModel
import Foundation

/// In-book search over one chapter's display text (PLAN 2 Reader, 10 search). Pure.
///
/// Latin letters and digits match whatever their case and width: "abc", "ABC", "ａｂｃ" and
/// "ＡＢＣ" are one query, as are "2024" and "２０２４". Everything else (Han characters,
/// kana, punctuation) matches itself only: a plain substring. The text and the query are
/// compared one UTF-16 unit against one, so a match's range is a range of the display text
/// as it is, which is what positions point into.
struct TextSearch: Sendable {
    /// The query folded, unit by unit.
    let needle: [UInt16]

    /// Nil for a query with nothing but white space in it. The query is trimmed and put in
    /// NFC, as the display text is (`TextNormalizer`).
    init?(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !trimmed.isEmpty else { return nil }
        needle = trimmed.utf16.map(Self.fold)
    }

    /// Every match in a text's UTF-16 units, in order, none overlapping the one before it;
    /// at most `limit`.
    func matches(in haystack: [UInt16], limit: Int = .max) -> [Range<Int>] {
        let count = needle.count
        guard count <= haystack.count, limit > 0 else { return [] }
        let first = needle[0]
        var found: [Range<Int>] = []
        var start = 0
        let last = haystack.count - count
        while start <= last {
            if Self.fold(haystack[start]) == first, matches(haystack, at: start) {
                found.append(start..<start + count)
                if found.count == limit { break }
                start += count
            } else {
                start += 1
            }
        }
        return found
    }

    private func matches(_ haystack: [UInt16], at start: Int) -> Bool {
        for offset in 1..<needle.count where Self.fold(haystack[start + offset]) != needle[offset] {
            return false
        }
        return true
    }

    /// A UTF-16 unit as the comparison sees it: ASCII and full-width Latin letters as ASCII
    /// lower case, full-width digits as ASCII digits, the letters of Latin-1 and Latin
    /// Extended-A/B in lower case where that is one unit; every other unit as it is.
    static func fold(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0x41...0x5A: return unit + 0x20
        case 0xFF21...0xFF3A: return 0x61 + (unit - 0xFF21)
        case 0xFF41...0xFF5A: return 0x61 + (unit - 0xFF41)
        case 0xFF10...0xFF19: return 0x30 + (unit - 0xFF10)
        case 0xC0...0x24F:
            guard let scalar = Unicode.Scalar(unit) else { return unit }
            let lower = scalar.properties.lowercaseMapping.utf16
            return lower.count == 1 ? lower[lower.startIndex] : unit
        default: return unit
        }
    }

    // MARK: - Snippets

    /// Units of context on each side of a match in a snippet (about 20 characters).
    static let contextUnits = 20
    /// The most units of context on one side when an edge moves out to take a whole word
    /// (`snippet`).
    static let maximumContextUnits = 2 * contextUnits
    /// What stands for a paragraph break inside a snippet, unless CJK punctuation ends the
    /// paragraph before it.
    static let paragraphSeparator = " · "

    /// The match with about `contextUnits` of text on each side (`units` are the text's
    /// UTF-16 units), on one line, "…" where the text goes on; and where the match is
    /// inside it (UTF-16 offsets).
    ///
    /// - The edges are whole characters (grapheme clusters), and never inside a word of a
    ///   script written with spaces (Latin, Cyrillic, Greek, Hangul, ...; an apostrophe
    ///   inside a word is part of it, and so is a ".", "," or ":" between two of its letters
    ///   or digits: "2,500,000", "3.14", "10:30", "example.com"): an edge that falls in one
    ///   moves to the nearer end of the word, out to at most `maximumContextUnits` from the
    ///   match. In Han, kana, Thai and the other scripts written without spaces, any
    ///   character boundary will do.
    /// - White space, line breaks and image placeholders at the edges are left out, and so
    ///   is punctuation that belongs to the text cut off: ". , ; : ! ? 。，、」”" and the like
    ///   at the start, opening quotes and brackets at the end. Punctuation that belongs to
    ///   the text kept is taken with it: an opening quote just before the start, a period or
    ///   a closing quote just after the end (not a "." that a letter or digit follows).
    /// - A paragraph break (a line break of the display text) becomes
    ///   `paragraphSeparator`, so a heading does not run into the paragraph after it; after
    ///   CJK sentence or clause punctuation (。！？，、；：, "……", "——"), closing quotes and
    ///   brackets after it included (。」, 。”), it becomes nothing, as the punctuation
    ///   already ends the paragraph. A quote or bracket alone ends nothing: "《背影》",
    ///   "（一）" and "「匆匆」" are headings. Image placeholders are left out.
    static func snippet(of match: Range<Int>, in units: [UInt16]) -> (text: String, match: Range<Int>) {
        let window = SnippetWindow(around: match, in: units)
        let chars = window.characters
        var lower = window.index(containing: max(match.lowerBound - contextUnits, 0))
        var upper = window.index(containing: min(match.upperBound + contextUnits, units.count) - 1) + 1
        let first = window.index(containing: match.lowerBound)
        let last = window.index(containing: match.upperBound - 1)
        lower = min(window.lowerWordEdge(lower, matchStart: first, target: match.lowerBound - contextUnits), first)
        upper = max(window.upperWordEdge(upper, matchEnd: last, target: match.upperBound + contextUnits), last + 1)
        while lower < first, chars[lower].isBlank || chars[lower].endsAClause { lower += 1 }
        while upper - 1 > last, chars[upper - 1].isBlank || chars[upper - 1].opensAClause { upper -= 1 }
        while lower > 0, chars[lower - 1].opensAClause { lower -= 1 }
        while upper < chars.count, chars[upper].endsAClause, !window.isInsideAToken(at: upper) { upper += 1 }

        var output: [UInt16] = []
        var matchStart: Int?
        var matchEnd: Int?
        var pendingBreak = false
        var previous: Int?
        if window.hasText(before: lower) { output.append(0x2026) }
        for index in lower..<upper {
            let char = chars[index]
            let endsMatch = matchStart != nil && matchEnd == nil && char.end >= match.upperBound
            if char.character.isNewline || char.character == ChapterContent.attachmentPlaceholder {
                if char.character.isNewline { pendingBreak = true }
                if endsMatch { matchEnd = output.count }
                continue
            }
            if pendingBreak, let previous, !window.endsWithCJKPunctuation(through: previous) {
                output.append(contentsOf: paragraphSeparator.utf16)
            }
            pendingBreak = false
            if matchStart == nil, char.end > match.lowerBound {
                matchStart = output.count + max(match.lowerBound - char.start, 0)
            }
            output.append(contentsOf: char.character.utf16)
            previous = index
            // A match can end inside a character (before a variation selector or a
            // combining mark): the search compares code units.
            if matchStart != nil, matchEnd == nil, char.end >= match.upperBound {
                matchEnd = output.count - (char.end - match.upperBound)
            }
        }
        if window.hasText(from: upper) { output.append(0x2026) }
        let start = matchStart ?? output.count
        return (String(decoding: output, as: UTF16.self), start..<max(matchEnd ?? output.count, start))
    }
}

/// The characters around a match that a snippet is cut from: far enough on each side for
/// `TextSearch.maximumContextUnits` and the character before an edge, so a snippet costs
/// the same however long the chapter is.
private struct SnippetWindow {
    struct Char {
        let character: Character
        /// UTF-16 offsets in the whole text.
        let start: Int
        let end: Int

        /// White space, a line break or an image placeholder.
        var isBlank: Bool { character.isWhitespace || character == ChapterContent.attachmentPlaceholder }
    }

    let characters: [Char]
    /// UTF-16 offsets of the window in the whole text.
    let start: Int
    let end: Int
    let textLength: Int

    init(around match: Range<Int>, in units: [UInt16]) {
        let margin = TextSearch.contextUnits + TextSearch.maximumContextUnits
        var start = max(match.lowerBound - margin, 0)
        var end = min(match.upperBound + margin, units.count)
        if start > 0, UTF16.isTrailSurrogate(units[start]) { start -= 1 }
        if end < units.count, UTF16.isTrailSurrogate(units[end]) { end += 1 }
        // Regional indicators pair into flags from the start of their run: a window that
        // starts between the two of one flag would pair every one after it wrongly, so it
        // starts at that flag's first. (One that ends between the two of a flag leaves only
        // its last indicator alone, past where any edge can fall.)
        if start > 0, Self.isRegionalIndicator(at: start, in: units) {
            var before = 0
            while start - 2 * (before + 1) >= 0, Self.isRegionalIndicator(at: start - 2 * (before + 1), in: units) {
                before += 1
            }
            if before % 2 == 1 { start -= 2 }
        }
        var characters: [Char] = []
        var offset = start
        for character in String(decoding: units[start..<end], as: UTF16.self) {
            let length = character.utf16.count
            characters.append(Char(character: character, start: offset, end: offset + length))
            offset += length
        }
        self.characters = characters
        self.start = start
        self.end = end
        textLength = units.count
    }

    /// Whether `units` hold a regional indicator (U+1F1E6...U+1F1FF, half of a flag) at
    /// `offset`.
    private static func isRegionalIndicator(at offset: Int, in units: [UInt16]) -> Bool {
        offset + 1 < units.count && units[offset] == 0xD83C && (0xDDE6...0xDDFF).contains(units[offset + 1])
    }

    /// The index of the character that holds the unit at `offset` (inside the window).
    func index(containing offset: Int) -> Int {
        var low = 0
        var high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if characters[middle].start <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Where a snippet starting at character `lower` starts instead, when `lower` is inside
    /// a word: the nearer of the word's start (when no farther than `maximumContextUnits`
    /// from the match) and the end of the part of the word before the match (when the word
    /// ends before it); `target` is where the context would start.
    func lowerWordEdge(_ lower: Int, matchStart first: Int, target: Int) -> Int {
        guard lower > 0, isInsideWord(at: lower) else { return lower }
        var inward = lower
        while inward < first, isInsideWord(at: inward) { inward += 1 }
        var outward = lower
        while outward > 0, isInsideWord(at: outward) { outward -= 1 }
        let inwardFits = inward < first || !isInsideWord(at: first)
        let outwardFits = (outward > 0 || start == 0)
            && characters[first].start - characters[outward].start <= TextSearch.maximumContextUnits
        switch (inwardFits, outwardFits) {
        case (true, true):
            return characters[inward].start - target <= target - characters[outward].start ? inward : outward
        case (false, true): return outward
        default: return inward
        }
    }

    /// Where a snippet ending before character `upper` ends instead, when `upper` is inside
    /// a word: as `lowerWordEdge`, at the other end.
    func upperWordEdge(_ upper: Int, matchEnd last: Int, target: Int) -> Int {
        guard upper < characters.count, isInsideWord(at: upper) else { return upper }
        var inward = upper
        while inward - 1 > last, isInsideWord(at: inward) { inward -= 1 }
        var outward = upper
        while outward < characters.count, isInsideWord(at: outward) { outward += 1 }
        let inwardFits = inward - 1 > last || !isInsideWord(at: last + 1)
        let outwardFits = (outward < characters.count || end == textLength)
            && characters[outward - 1].end - characters[last].end <= TextSearch.maximumContextUnits
        switch (inwardFits, outwardFits) {
        case (true, true):
            return target - characters[inward - 1].end <= characters[outward - 1].end - target ? inward : outward
        case (false, true): return outward
        default: return inward
        }
    }

    /// Whether the boundary before character `index` is inside a word: between two word
    /// characters, or on either side of a ".", "," or ":" that has one on each side
    /// ("2,500,000", "3.14", "10:30", "example.com"; as Unicode's word boundaries keep
    /// numbers whole, UAX #29 WB6, WB7, WB11, WB12).
    private func isInsideWord(at index: Int) -> Bool {
        guard index > 0, index < characters.count else { return false }
        let before = characters[index - 1]
        let after = characters[index]
        if before.isWordCharacter, after.isWordCharacter { return true }
        if before.isWordCharacter, after.joinsAWord {
            return index + 1 < characters.count && characters[index + 1].isWordCharacter
        }
        if before.joinsAWord, after.isWordCharacter {
            return index >= 2 && characters[index - 2].isWordCharacter
        }
        return false
    }

    /// Whether character `index` is a ".", "," or ":" with a letter or digit right after
    /// it ("3.14", "example.com"): inside a token, not the end of a clause.
    func isInsideAToken(at index: Int) -> Bool {
        characters[index].joinsAWord && index + 1 < characters.count && characters[index + 1].isWordCharacter
    }

    /// Whether the text has something to show before character `index`.
    func hasText(before index: Int) -> Bool {
        start > 0 || characters[..<index].contains { !$0.isBlank }
    }

    /// Whether the text has something to show from character `index` on.
    func hasText(from index: Int) -> Bool {
        end < textLength || characters[index...].contains { !$0.isBlank }
    }

    /// Whether the text up to character `index` ends a sentence or clause with CJK
    /// punctuation, closing quotes and brackets after it aside: "。", "。」", "。”", "，",
    /// "……" or "——", or one "…" or "—" after a Han character. A quote or bracket alone
    /// ends nothing: "《背影》", "（一）", "【第一卷】" and "「匆匆」" are headings.
    func endsWithCJKPunctuation(through index: Int) -> Bool {
        var index = index
        while index > 0,
              characters[index].isClosing || characters[index].character == "\"" || characters[index].character == "'" {
            index -= 1
        }
        let character = characters[index].character
        if character.isCJKPunctuation { return characters[index].endsAClause && !characters[index].isClosing }
        guard character == "…" || character == "—" else { return false }
        var run = 0
        while index >= 0, characters[index].character == character {
            run += 1
            index -= 1
        }
        if run >= 2 { return true }
        guard index >= 0 else { return false }
        return characters[index].character.isCJKPunctuation || characters[index].character.isUnspacedScript
    }
}

private extension SnippetWindow.Char {
    /// A letter, digit or apostrophe of a script written with spaces between words.
    var isWordCharacter: Bool {
        if character == "'" || character == "\u{2019}" { return true }
        return (character.isLetter || character.isNumber) && !character.isUnspacedScript
    }

    /// A ".", "," or ":" (or the Arabic decimal and thousands separators), which joins the
    /// letters or digits on its two sides into one word (`SnippetWindow.isInsideWord`).
    var joinsAWord: Bool {
        ".,:\u{066B}\u{066C}".contains(character)
    }

    /// Punctuation that ends what comes before it: a closing quote or bracket, or clause
    /// and sentence punctuation (. , ; : ! ? … 。，、；：！？).
    var endsAClause: Bool {
        if isClosing { return true }
        return ".,;:!?\u{2026}\u{3001}\u{3002}\u{FF01}\u{FF0C}\u{FF0E}\u{FF1A}\u{FF1B}\u{FF1F}\u{FF61}\u{FF64}"
            .contains(character)
    }

    /// An opening quote or bracket.
    var opensAClause: Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .openPunctuation, .initialPunctuation: return true
        default: return false
        }
    }

    /// A closing quote or bracket (not the ASCII quotes, which open as well as close).
    var isClosing: Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .closePunctuation, .finalPunctuation: return true
        default: return false
        }
    }
}

private extension Character {
    /// Han, kana, bopomofo, Thai, Lao, Khmer or Myanmar: scripts written without spaces
    /// between words, so a snippet may end between any two of their characters.
    var isUnspacedScript: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        if scalar.properties.isIdeographic { return true }
        switch scalar.value {
        case 0x0E00...0x0EFF, // Thai, Lao
             0x1000...0x109F, // Myanmar
             0x1780...0x17FF, // Khmer
             0x3040...0x30FF, // Hiragana, Katakana
             0x3100...0x312F, 0x31A0...0x31BF, // Bopomofo
             0x31F0...0x31FF, // Katakana phonetic extensions
             0xFF66...0xFF9F: // Half-width katakana
            return true
        default:
            return false
        }
    }

    /// Punctuation of CJK text: the CJK Symbols and Punctuation block (。、「」『』…), the
    /// full-width and half-width forms' punctuation (！？，：；）．｡), and the vertical and
    /// compatibility forms.
    var isCJKPunctuation: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F, 0xFE10...0xFE1F, 0xFE30...0xFE4F,
             0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65:
            return true
        default:
            return false
        }
    }
}
