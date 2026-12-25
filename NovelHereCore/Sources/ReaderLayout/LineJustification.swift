import CoreGraphics
import CoreText
import Foundation

/// How a page's justified lines are spread (PLAN 4.5 "Justification"). The lines break where
/// CoreText broke them, so the pages stay the paginator's; only the room each line has left
/// over is handed out again.
///
/// CoreText justifies a line by widening its word spaces up to a limit and then spacing out
/// every glyph, Latin letters included: a line of few words before one that did not fit
/// came out letter-spaced ("aloud, sentence by sentence, and"), and a Chinese line spread
/// the letters of a Latin word in it ("N o v e l H e r e继续") and gave the spaces around one
/// most of the room. Instead, the room is shared equally by the line's gaps:
/// - a word space (U+0020, U+00A0);
/// - a gap with a CJK character (Han, kana, bopomofo, CJK and full-width punctuation) on
///   either side, so a Latin word or a run of digits in Chinese text keeps its letters
///   together and moves as one. As in Chinese and Japanese typesetting, none is opened
///   after an opening bracket or quotation mark, or before a closing one or a comma, stop,
///   colon, semicolon, question or exclamation mark, which stay with their text; nor inside
///   …… and ——, which are not CJK characters.
///
/// The room goes in as kerning after the character before each gap, so the line is still
/// one `CTLine` of the page's string: highlights, hit testing and drawing follow it as they
/// follow CoreText's own lines. The spaces the line ends with are kerned to no width, as
/// CoreText's justified lines have them. The string is set a second time for this (one
/// more typesetter per page or slice).
///
/// A line with no such gap (one long word, a run of digits) keeps its natural spacing. So
/// does an English line that would exceed the word spacing limit,
/// or a CJK line that would exceed `maximumGapStretch`. Lines with
/// right-to-left text are CoreText's, as before: left at their natural spacing when
/// justification spreads them by more than `maximumRightToLeftJustification` em between
/// glyphs.
enum LineJustification {
    /// InDesign's default maximum word spacing is 133% of the standard space.
    /// https://helpx.adobe.com/indesign/desktop/format-and-style-text/tabs-indents-and-spacing/adjust-text-spacing.html
    static let maximumWordSpaceExpansion: CGFloat = 0.33
    /// The most room a justified line gives each of its gaps, in em of the body font.
    static let maximumGapStretch: CGFloat = 3
    /// The most space CoreText's justification of a right-to-left line may add between two
    /// glyphs, in em of the body font.
    static let maximumRightToLeftJustification: CGFloat = 0.15

    enum Fit: Equatable {
        /// CoreText's line, as the frame laid it out: not justified (a paragraph's last
        /// line, a centered one), or right to left.
        case asLaidOut
        /// Its room shared by its gaps.
        case justified
        /// At its natural spacing, short of the column.
        case natural
    }

    /// The frame's lines (`frameLines`, of a frame of `string` whose typesetter is
    /// `typesetter`), each as it is shown.
    static func fit(
        _ frameLines: [CTLine], of string: NSAttributedString, typesetter: CTTypesetter, em: CGFloat, language: String?
    ) -> [(line: CTLine, fit: Fit)] {
        // Untagged books (including OCR) may have no language even for English text.
        let limitWordSpaces = language.map { Locale.Language(identifier: $0).languageCode == .english } ?? true
        let units = string.string as NSString
        var fitted: [(line: CTLine, fit: Fit)] = []
        var kerned: NSMutableAttributedString?
        var justified: [Int] = []
        for line in frameLines {
            let range = CTLineGetStringRange(line)
            let natural = CTTypesetterCreateLine(typesetter, range)
            let spread = visibleWidth(of: line) - visibleWidth(of: natural)
            guard spread > 0.01 else {
                fitted.append((line, .asLaidOut))
                continue
            }
            if hasRightToLeftRun(line) {
                let glyphGaps = CGFloat(max(CTLineGetGlyphCount(natural) - 1, 1))
                fitted.append(spread > glyphGaps * em * maximumRightToLeftJustification ? (natural, .natural) : (line, .asLaidOut))
                continue
            }
            let gaps = self.gaps(in: units, range.location..<(range.location + range.length))
            guard !gaps.isEmpty else {
                fitted.append((natural, .natural))
                continue
            }
            let share = spread / CGFloat(gaps.count)
            // For word-only justification measure the space in its own font, including
            // any changes of face or size. Mixed CJK lines retain their shared gap limit.
            let wordOnly = limitWordSpaces && gaps.allSatisfy { isWordSpace(firstScalar(of: units, at: $0.lowerBound)) }
            let tooLoose = wordOnly ? gaps.contains { gap in
                let width = CTLineGetOffsetForStringIndex(natural, gap.upperBound, nil)
                    - CTLineGetOffsetForStringIndex(natural, gap.lowerBound, nil)
                return share > width * maximumWordSpaceExpansion
            } : share > maximumGapStretch * em
            if tooLoose {
                fitted.append((natural, .natural))
                continue
            }
            let string = kerned ?? NSMutableAttributedString(attributedString: string)
            kerned = string
            // Gaps side by side (a run of Han characters) take one attribute run, which
            // CoreText sets faster than one per character.
            for run in joined(gaps) { addKern(share, to: string, in: run) }
            // The spaces the line ends with take no room, as in CoreText's justified lines:
            // the line ends at the column's edge, caret and highlights included.
            for (offset, advance) in trailingAdvances(of: natural, units: units) { addKern(-advance, to: string, in: offset..<(offset + 1)) }
            justified.append(fitted.count)
            fitted.append((line, .justified))
        }
        if let kerned {
            let spreadTypesetter = CTTypesetterCreateWithAttributedString(kerned)
            for index in justified {
                fitted[index].line = CTTypesetterCreateLine(spreadTypesetter, CTLineGetStringRange(fitted[index].line))
            }
        }
        return fitted
    }

    /// The characters of `units[range]` (one line) after which the line's room goes, each a
    /// whole character (a surrogate pair, a character with its marks), in text order.
    static func gaps(in units: NSString, _ range: Range<Int>) -> [Range<Int>] {
        var characters: [(range: Range<Int>, scalar: UInt32)] = []
        var index = range.lowerBound
        while index < range.upperBound {
            let composed = units.rangeOfComposedCharacterSequence(at: index)
            let end = min(composed.location + composed.length, range.upperBound)
            characters.append((index..<end, firstScalar(of: units, at: index)))
            index = end
        }
        // Spaces before the line's first character (a paragraph's leading spaces) and after
        // its last stay as they are.
        guard let first = characters.firstIndex(where: { !isWhitespace($0.scalar) }),
              let last = characters.lastIndex(where: { !isWhitespace($0.scalar) })
        else { return [] }
        var gaps: [Range<Int>] = []
        for index in first..<last {
            let before = characters[index].scalar
            let after = characters[index + 1].scalar
            if isWordSpace(before) {
                gaps.append(characters[index].range)
            } else if !isWhitespace(before), !isWhitespace(after), isCJK(before) || isCJK(after),
                      !opensText(before), !closesText(after) {
                gaps.append(characters[index].range)
            }
        }
        return gaps
    }

    private static func addKern(_ kern: Double, to string: NSMutableAttributedString, in range: Range<Int>) {
        string.enumerateAttribute(.coreTextKern, in: NSRange(range)) { value, range, _ in
            let existing = (value as? NSNumber)?.doubleValue ?? 0
            string.addAttribute(.coreTextKern, value: NSNumber(value: kern + existing), range: range)
        }
    }

    /// The whitespace characters the line ends with, each with its advance.
    private static func trailingAdvances(of line: CTLine, units: NSString) -> [(offset: Int, advance: Double)] {
        let range = CTLineGetStringRange(line)
        var start = range.location + range.length
        while start > range.location, isWhitespace(UInt32(units.character(at: start - 1))) { start -= 1 }
        guard start < range.location + range.length else { return [] }
        var advances: [Int: Double] = [:]
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var indices = [CFIndex](repeating: 0, count: count)
            var sizes = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &sizes)
            for (index, size) in zip(indices, sizes) where index >= start {
                advances[index, default: 0] += Double(size.width)
            }
        }
        return advances.sorted { $0.key < $1.key }.map { (offset: $0.key, advance: $0.value) }
    }

    /// Sorted ranges with those that meet made one.
    private static func joined(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var joined: [Range<Int>] = []
        for range in ranges {
            if let last = joined.last, last.upperBound == range.lowerBound {
                joined[joined.count - 1] = last.lowerBound..<range.upperBound
            } else {
                joined.append(range)
            }
        }
        return joined
    }

    /// Spaces that separate words, which justification widens.
    static func isWordSpace(_ scalar: UInt32) -> Bool {
        scalar == 0x20 || scalar == 0xA0
    }

    static func isWhitespace(_ scalar: UInt32) -> Bool {
        Unicode.Scalar(scalar).map { $0.properties.isWhitespace } ?? false
    }

    /// Han, kana and bopomofo, the radicals and strokes, and CJK, full-width and vertical
    /// punctuation: characters set one em apart, between which Chinese and Japanese text
    /// takes its room. Hangul is not: Korean is spaced by words.
    static func isCJK(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x2E80...0x2FDF, 0x3000...0x303F, 0x3040...0x30FF, 0x3100...0x312F, 0x31A0...0x31FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE10...0xFE1F, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    /// An opening bracket or quotation mark, which stays with the text after it.
    static func opensText(_ scalar: UInt32) -> Bool {
        guard let character = Unicode.Scalar(scalar) else { return false }
        switch character.properties.generalCategory {
        case .openPunctuation, .initialPunctuation: return true
        default: return false
        }
    }

    /// A closing bracket or quotation mark, or a comma, stop, colon, semicolon, question or
    /// exclamation mark, which stay with the text before them.
    static func closesText(_ scalar: UInt32) -> Bool {
        switch scalar {
        case 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 0x2C, 0x2E, 0x3A, 0x3B, 0x21, 0x3F:
            return true
        default:
            guard let character = Unicode.Scalar(scalar) else { return false }
            switch character.properties.generalCategory {
            case .closePunctuation, .finalPunctuation: return true
            default: return false
            }
        }
    }

    private static func firstScalar(of units: NSString, at index: Int) -> UInt32 {
        let unit = units.character(at: index)
        guard UTF16.isLeadSurrogate(unit), index + 1 < units.length else { return UInt32(unit) }
        let trail = units.character(at: index + 1)
        guard UTF16.isTrailSurrogate(trail) else { return UInt32(unit) }
        return 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(trail) - 0xDC00)
    }

    private static func hasRightToLeftRun(_ line: CTLine) -> Bool {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { CTRunGetStatus($0).contains(.rightToLeft) }
    }

    /// A line's width without the spaces it ends with.
    static func visibleWidth(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
    }
}
