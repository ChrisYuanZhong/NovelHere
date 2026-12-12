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
    /// How far, in UTF-16 units, an edge in a script written without spaces looks each way
    /// for punctuation or white space to end at before it looks for the end of a word
    /// (`snippet`): those end a word, where the system's segmentation can err
    /// ("凝然的双眼前过去" is 双|眼前 to it, so an edge there would show "…凝然的双"), unless
    /// they are inside a word of a script written with spaces ("3.14", "10:30", "don't").
    static let clauseBreakReach = contextUnits / 4
    /// What stands for a paragraph break inside a snippet, unless CJK punctuation ends the
    /// paragraph before it.
    static let paragraphSeparator = " · "

    /// The match with about `contextUnits` of text on each side (`units` are the text's
    /// UTF-16 units), on one line, "…" where the text goes on; and where the match is
    /// inside it (UTF-16 offsets).
    ///
    /// - The edges are whole characters (grapheme clusters), and never inside a word: an
    ///   edge that falls in one moves to the nearer end of the word, out to at most
    ///   `maximumContextUnits` from the match. White space, punctuation and a change of
    ///   script always end a word.
    ///   - In a script written with spaces (Latin, Cyrillic, Greek, Hangul, ...) a word is a
    ///     run of letters and digits; an apostrophe inside it is part of it, and so is a ".",
    ///     "," or ":" between two of its letters or digits: "2,500,000", "3.14", "10:30",
    ///     "example.com". Of two ends as near, the edge takes the inner one.
    ///   - In Han, kana, Thai, Lao, Khmer, Myanmar and the other scripts written without
    ///     spaces, an edge first moves to the nearest punctuation or white space (or the
    ///     text's start or end) no more than `clauseBreakReach` from where it falls (，。、；
    ///     ：！？ and the like always end a word; a ".", "," or ":" between letters or
    ///     digits, or an apostrophe inside a word, as in "3.14", "10:30" or "don't", does
    ///     not, so such a word nearby stays whole); failing that, the words are the ones the
    ///     system's word segmentation finds (`WordSegmenter`: 燕子, 为什么, 饭碗, テキスト),
    ///     looked up only near the edge, never in the whole chapter. Of two ends as near
    ///     (or two breaks), the edge takes the outer one, so a word of two characters cut
    ///     in the middle is kept rather than dropped.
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
    ///
    /// `words` segments the text near an edge that falls between two characters of a script
    /// written without spaces; a search passes one for all its snippets, as making one costs
    /// more than segmenting a dozen edges.
    static func snippet(
        of match: Range<Int>, in units: [UInt16], words: WordSegmenter = WordSegmenter()
    ) -> (text: String, match: Range<Int>) {
        let window = SnippetWindow(around: match, in: units)
        let chars = window.characters
        let (lower, upper) = edges(of: match, in: window, units: units, words: words)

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

    /// The part of the text (UTF-16 offsets of `units`) that `snippet` shows, the match
    /// included: from its first character's start to its last one's end, line breaks and
    /// image placeholders inside it included.
    static func snippetRange(
        of match: Range<Int>, in units: [UInt16], words: WordSegmenter = WordSegmenter()
    ) -> Range<Int> {
        let window = SnippetWindow(around: match, in: units)
        let (lower, upper) = edges(of: match, in: window, units: units, words: words)
        return window.characters[lower].start..<window.characters[upper - 1].end
    }

    /// Where `snippet` starts and ends: indices of `window.characters`, `upper` past the last
    /// character shown.
    private static func edges(
        of match: Range<Int>, in window: SnippetWindow, units: [UInt16], words: WordSegmenter
    ) -> (lower: Int, upper: Int) {
        let chars = window.characters
        var lower = window.index(containing: max(match.lowerBound - contextUnits, 0))
        var upper = window.index(containing: min(match.upperBound + contextUnits, units.count) - 1) + 1
        let first = window.index(containing: match.lowerBound)
        let last = window.index(containing: match.upperBound - 1)
        let lowerTarget = match.lowerBound - contextUnits
        let upperTarget = match.upperBound + contextUnits
        // An edge's words are segmented from the window on its side of the match and
        // `contextUnits` into the match (or past it), so the segmentation sees the words on
        // both sides of the match's own ends.
        lower = window.clauseBreak(at: lower, nearest: lowerTarget, among: 0...first, outward: .lower)
            ?? min(window.lowerWordEdge(
                lower, matchStart: first, target: lowerTarget,
                unspacedBreaks: window.unspacedWordBreaks(
                    at: lower, in: window.start..<match.lowerBound + contextUnits, of: units, using: words)), first)
        upper = window.clauseBreak(at: upper, nearest: upperTarget, among: last + 1...chars.count, outward: .upper)
            ?? max(window.upperWordEdge(
                upper, matchEnd: last, target: upperTarget,
                unspacedBreaks: window.unspacedWordBreaks(
                    at: upper, in: match.upperBound - contextUnits..<window.end, of: units, using: words)), last + 1)
        while lower < first, chars[lower].isBlank || chars[lower].endsAClause { lower += 1 }
        while upper - 1 > last, chars[upper - 1].isBlank || chars[upper - 1].opensAClause { upper -= 1 }
        while lower > 0, chars[lower - 1].opensAClause { lower -= 1 }
        while upper < chars.count, chars[upper].endsAClause, !window.isInsideAToken(at: upper) { upper += 1 }
        return (lower, upper)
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

        /// Punctuation (，。、；：！？「」——…, and Latin's), white space, a line break or an
        /// image placeholder: what ends a word in any script.
        var isPunctuationOrBlank: Bool { isBlank || character.isPunctuation }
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

    /// Which way is away from the match: toward the text's start (the snippet's lower edge)
    /// or its end (the upper edge).
    enum Side { case lower, upper }

    /// Whether the boundary before character `index` falls between two characters of a
    /// script written without spaces.
    func isUnspaced(at index: Int) -> Bool {
        index > 0 && index < characters.count
            && characters[index - 1].character.isUnspacedScript && characters[index].character.isUnspacedScript
    }

    /// Where an edge at the boundary before character `edge` moves when it falls between two
    /// characters of a script written without spaces: to the boundary among `candidates`
    /// (boundary indices) next to punctuation or white space, or at the text's start or end,
    /// that is nearest to `target` (a UTF-16 offset) and no farther from it than
    /// `TextSearch.clauseBreakReach`; of two as near, the one farther from the match (toward
    /// `outward`). Nil when the edge is elsewhere or no such boundary is in reach.
    func clauseBreak(at edge: Int, nearest target: Int, among candidates: ClosedRange<Int>, outward: Side) -> Int? {
        guard isUnspaced(at: edge) else { return nil }
        var nearest: (index: Int, distance: Int)?
        // From the outer end in, so that of two as near the outer one stays.
        let ordered = outward == .lower ? Array(candidates) : candidates.reversed()
        for index in ordered where isClauseBreak(at: index) {
            let offset = index < characters.count ? characters[index].start : end
            let distance = abs(offset - target)
            if distance <= TextSearch.clauseBreakReach, distance < nearest?.distance ?? .max {
                nearest = (index, distance)
            }
        }
        return nearest?.index
    }

    /// Whether the boundary before character `index` (`characters.count` for the window's
    /// end) has punctuation or white space on one side of it, or is the text's start or end;
    /// not one inside a run of one punctuation mark ("——", "……", "！！"), nor one inside a
    /// word of a script written with spaces: the "." of "3.14", the ":" of "10:30", the
    /// apostrophe of "don't" (`isInsideWord`).
    private func isClauseBreak(at index: Int) -> Bool {
        if index == 0 { return start == 0 }
        if index == characters.count { return end == textLength }
        let before = characters[index - 1]
        let after = characters[index]
        if before.character == after.character, !after.isBlank { return false }
        if isInsideWord(at: index, unspacedBreaks: nil) { return false }
        return before.isPunctuationOrBlank || after.isPunctuationOrBlank
    }

    /// The word boundaries (UTF-16 offsets in the whole text) that `words` finds in the
    /// window's part of `range`, when the boundary before character `index` falls between two
    /// characters of a script written without spaces; nil otherwise, as then no edge
    /// measured from it needs them (a word of a script written with spaces never runs into
    /// one written without them). `range` is cut to the window and widened to whole
    /// characters, so what is segmented is bounded whatever the chapter's length.
    func unspacedWordBreaks(
        at index: Int, in range: Range<Int>, of units: [UInt16], using words: WordSegmenter
    ) -> Set<Int>? {
        guard isUnspaced(at: index) else { return nil }
        let lower = characters[self.index(containing: max(range.lowerBound, start))].start
        let upper = characters[self.index(containing: min(range.upperBound, end) - 1)].end
        return words.boundaries(of: lower..<upper, in: units)
    }

    /// Where a snippet starting at character `lower` starts instead, when `lower` is inside
    /// a word: the nearer of the word's start (when no farther than `maximumContextUnits`
    /// from the match) and the end of the part of the word before the match (when the word
    /// ends before it); `target` is where the context would start. Of two as near, the
    /// inner in a script written with spaces and the outer in one without them.
    /// `unspacedBreaks` are the word boundaries around `lower` in a script written without
    /// spaces (`unspacedWordBreaks`).
    func lowerWordEdge(_ lower: Int, matchStart first: Int, target: Int, unspacedBreaks: Set<Int>?) -> Int {
        let inside = { isInsideWord(at: $0, unspacedBreaks: unspacedBreaks) }
        guard lower > 0, inside(lower) else { return lower }
        let outerOnTies = isUnspaced(at: lower)
        var inward = lower
        while inward < first, inside(inward) { inward += 1 }
        var outward = lower
        while outward > 0, inside(outward) { outward -= 1 }
        let inwardFits = inward < first || !inside(first)
        let outwardFits = (outward > 0 || start == 0)
            && characters[first].start - characters[outward].start <= TextSearch.maximumContextUnits
        switch (inwardFits, outwardFits) {
        case (true, true):
            let inwardDistance = characters[inward].start - target
            let outwardDistance = target - characters[outward].start
            return inwardDistance < outwardDistance || (inwardDistance == outwardDistance && !outerOnTies)
                ? inward : outward
        case (false, true): return outward
        default: return inward
        }
    }

    /// Where a snippet ending before character `upper` ends instead, when `upper` is inside
    /// a word: as `lowerWordEdge`, at the other end.
    func upperWordEdge(_ upper: Int, matchEnd last: Int, target: Int, unspacedBreaks: Set<Int>?) -> Int {
        let inside = { isInsideWord(at: $0, unspacedBreaks: unspacedBreaks) }
        guard upper < characters.count, inside(upper) else { return upper }
        let outerOnTies = isUnspaced(at: upper)
        var inward = upper
        while inward - 1 > last, inside(inward) { inward -= 1 }
        var outward = upper
        while outward < characters.count, inside(outward) { outward += 1 }
        let inwardFits = inward - 1 > last || !inside(last + 1)
        let outwardFits = (outward < characters.count || end == textLength)
            && characters[outward - 1].end - characters[last].end <= TextSearch.maximumContextUnits
        switch (inwardFits, outwardFits) {
        case (true, true):
            let inwardDistance = target - characters[inward - 1].end
            let outwardDistance = characters[outward - 1].end - target
            return inwardDistance < outwardDistance || (inwardDistance == outwardDistance && !outerOnTies)
                ? inward : outward
        case (false, true): return outward
        default: return inward
        }
    }

    /// Whether the boundary before character `index` is inside a word. Between two
    /// characters of a script written without spaces: when it is not one of
    /// `unspacedBreaks` (with none, any boundary there will do). Otherwise: between two word
    /// characters, or on either side of a ".", "," or ":" that has one on each side
    /// ("2,500,000", "3.14", "10:30", "example.com"; as Unicode's word boundaries keep
    /// numbers whole, UAX #29 WB6, WB7, WB11, WB12).
    private func isInsideWord(at index: Int, unspacedBreaks: Set<Int>?) -> Bool {
        guard index > 0, index < characters.count else { return false }
        let before = characters[index - 1]
        let after = characters[index]
        if isUnspaced(at: index) { return unspacedBreaks.map { !$0.contains(after.start) } ?? false }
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

/// The system's word segmentation (`CFStringTokenizer`, word boundaries), which a snippet
/// uses to keep the words of Han, kana, Thai, Lao, Khmer and Myanmar whole at its edges
/// (`TextSearch.snippet`). Not for sharing between tasks: one search makes one and uses it
/// for every snippet, as making the tokenizer (0.15 ms on a Mac) costs more than segmenting
/// one edge's text with it: 0.01 ms of Chinese, 0.03 ms of Japanese, 0.2 ms of Thai.
final class WordSegmenter {
    /// The root locale, with no language's own rules: Unicode's word boundaries, and the
    /// system's dictionaries for Han and kana, Thai, Lao, Khmer and Myanmar, whatever the
    /// book's language. A Chinese or Japanese locale segments with one language's lexicon
    /// and splits the others' words: zh_CN splits traditional 花園 and Japanese 単語, zh_TW
    /// simplified 时候 and 为什么, ja_JP Chinese 为什么 and 但是 (macOS 27). The root locale
    /// keeps all of these whole and finds the same words as zh_CN in the simplified sample
    /// book; being fixed, it also makes the snippets the same on every device, whatever its
    /// language.
    private let locale = CFLocaleCreate(nil, CFLocaleIdentifier(rawValue: "" as CFString))
    private var tokenizer: CFStringTokenizer?
    /// The UTF-16 units segmented so far (tests check that a snippet's cost does not grow
    /// with the chapter).
    private(set) var segmentedUnits = 0

    /// The word boundaries in `units[range]`, as UTF-16 offsets in `units`; `range`'s own
    /// ends among them. A word that `range` cuts is split at the cut: a caller segments
    /// past where its answers matter.
    func boundaries(of range: Range<Int>, in units: [UInt16]) -> Set<Int> {
        segmentedUnits += range.count
        var boundaries: Set<Int> = [range.lowerBound, range.upperBound]
        guard !range.isEmpty else { return boundaries }
        let string = units[range].withUnsafeBufferPointer { CFStringCreateWithCharacters(nil, $0.baseAddress, $0.count) }
        let whole = CFRange(location: 0, length: range.count)
        let tokenizer: CFStringTokenizer
        if let reused = self.tokenizer {
            CFStringTokenizerSetString(reused, string, whole)
            tokenizer = reused
        } else {
            tokenizer = CFStringTokenizerCreate(nil, string, whole, kCFStringTokenizerUnitWordBoundary, locale)
            self.tokenizer = tokenizer
        }
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            boundaries.insert(range.lowerBound + token.location)
            boundaries.insert(range.lowerBound + token.location + token.length)
        }
        return boundaries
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
    /// between words, whose words a snippet finds with `WordSegmenter`.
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
