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

    /// The match with about `contextUnits` of text on each side (`units` are the text's
    /// UTF-16 units), line breaks folded into spaces and image placeholders left out, "…"
    /// where the text goes on; and where the match is inside it.
    static func snippet(of match: Range<Int>, in units: [UInt16]) -> (text: String, match: Range<Int>) {
        var lower = max(match.lowerBound - contextUnits, 0)
        var upper = min(match.upperBound + contextUnits, units.count)
        // Never half a surrogate pair at either end.
        if lower > 0, UTF16.isTrailSurrogate(units[lower]) { lower -= 1 }
        if upper < units.count, UTF16.isTrailSurrogate(units[upper]) { upper += 1 }
        var output: [UInt16] = []
        var matchStart = 0
        var matchEnd = 0
        if lower > 0 { output.append(0x2026) }
        for index in lower..<upper {
            if index == match.lowerBound { matchStart = output.count }
            let unit = units[index]
            switch unit {
            case 0x0A, 0x0D: if output.last != 0x20 { output.append(0x20) }
            case 0xFFFC: break
            default: output.append(unit)
            }
            if index + 1 == match.upperBound { matchEnd = output.count }
        }
        if upper < units.count { output.append(0x2026) }
        return (String(decoding: output, as: UTF16.self), matchStart..<max(matchEnd, matchStart))
    }
}
