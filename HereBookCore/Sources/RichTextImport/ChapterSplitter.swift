import CoreModel
import Foundation
import TXTImport

/// Cuts a whole document (`RichDocument`) into chapters and a table of contents, the same way
/// for RTF, HTML and Markdown:
///
/// 1. At the document's own headings: every heading of the top-most level that occurs at
///    least twice (h1, else h2, ...) starts a chapter, and so does a heading above that
///    level after the first chapter (a lone "Appendix" h1 among h2 chapters; the book's
///    title before them stays in the untitled front text). Headings one level further down
///    get entries of their own inside their chapters. A chapter's number and name set as
///    two headings of the same level ("Chapter 1", then "Departure") start one chapter.
/// 2. Without such headings, at the paragraphs TXTImport's chapter rules take for headings
///    (第X章, Chapter N, ...), with TXT's treatment of a heading printed twice and of a
///    contents list at the start.
/// 3. Without either, the document is one chapter.
///
/// A chapter longer than `maxChapterLength` is cut further: at the next heading level it
/// holds (or TXT's rules inside it), then into parts of about `splitLength` at paragraph
/// boundaries, as TXT does. The table of contents follows TXT's convention, so
/// `TXTBook.continuations(chapterCount:toc:)` tells the parts apart: the first part of a
/// headed stretch has a titled entry, its later parts none, and every part of untitled text
/// an untitled one. A heading's title is its text in one line: a heading set on two lines
/// (or two stacked headings) gives "Chapter 1 Departure".
struct ChapterSplitter {
    struct Settings: Sendable {
        var rules: [ChapterRule] = ChapterRule.defaults
        /// TXT's longest heading line.
        var maxTitleLength = HeadingRules.defaultMaxTitleLength
        /// TXT's part size (`TXTBook.Options.splitLength`).
        var splitLength = 6_000
        /// TXT's longest chapter before it is cut into parts (`TXTBook.Options.maxChapterLength`).
        var maxChapterLength = 20_000
    }

    struct Result: Sendable {
        var chapters: [ChapterContent]
        var toc: [TOCEntry]
        /// Where the document's anchors ended up.
        var anchors: [String: TextPosition]
        /// The heading that names the book, if one does: the document's first heading, when it
        /// ranks above the chapters' headings (or, among headings that never repeat, ranks
        /// highest) and the chapter rules take it for no chapter heading. Never a chapter's
        /// own heading, so a book of "# Chapter 1", "# Chapter 2" has none.
        var title: String?
    }

    /// Untitled front text of at most this many UTF-16 units is flagged `isFrontMatter`, as
    /// in TXTImport (`TXTBook.frontMatterMaxLength`).
    static let frontMatterMaxLength = 1_000
    /// This many headings in a row with no text between them are a contents list (TXT's rule).
    static let contentsListMinimum = 3
    /// Most lines of a heading (its own, or stacked headings) its title is made of.
    static let maxTitleLines = 3

    /// A stretch of the document that starts a chapter: under one heading, or untitled text.
    private struct Stretch {
        /// UTF-16 offsets in the document; starts at a paragraph start, ends at a paragraph end.
        var range: Range<Int>
        /// Paragraph indices.
        var paragraphs: Range<Int>
        /// The heading's text; "" for untitled text.
        var title: String
        /// The TOC level of its entry.
        var level: Int
        /// The first paragraph is the stretch's heading.
        var isHeaded: Bool
        /// How many paragraphs, from the first, are its heading's lines; 0 when untitled.
        var headingLines: Int
        var isContentsList = false

        /// It is nothing but its heading.
        var isHeadingOnly: Bool { isHeaded && paragraphs.count <= headingLines }
    }

    /// One chapter of the result: a stretch, or one part of it.
    private struct Piece {
        var range: Range<Int>
        var stretch: Int
        var part: Int
        var partCount: Int
    }

    private let document: RichDocument
    private let settings: Settings
    private let units: [UInt16]
    /// UTF-16 ranges of the paragraphs, in order; none is empty.
    private let paragraphs: [Range<Int>]
    /// Paragraph index -> the (top-most) heading level a heading run in it marks.
    private let headingLevels: [Int: Int]
    /// Paragraph index of a heading -> how many paragraphs its heading covers (a heading set
    /// on two lines covers two), at least 1.
    private let headingSpans: [Int: Int]

    private init(document: RichDocument, settings: Settings) {
        self.document = document
        self.settings = settings
        let units = Array(document.text.utf16)
        var paragraphs: [Range<Int>] = []
        var start = 0
        for index in 0...units.count where index == units.count || units[index] == 0x0A {
            if index > start { paragraphs.append(start..<index) }
            start = index + 1
        }
        self.units = units
        self.paragraphs = paragraphs
        var levels: [Int: Int] = [:]
        var spans: [Int: Int] = [:]
        for run in document.styleRuns {
            guard case .heading(let level) = run.kind, (1...6).contains(level),
                  let paragraph = Self.index(of: run.range.lowerBound, in: paragraphs)
            else { continue }
            levels[paragraph] = min(levels[paragraph] ?? level, level)
            var end = min(run.range.upperBound, units.count)
            while end > run.range.lowerBound + 1, units[end - 1] == 0x0A { end -= 1 }
            let last = Self.index(of: max(end - 1, run.range.lowerBound), in: paragraphs) ?? paragraph
            spans[paragraph] = max(spans[paragraph] ?? 1, last - paragraph + 1)
        }
        // A heading's lines end where the next heading starts.
        let starts = levels.keys.sorted()
        for (index, paragraph) in starts.enumerated() where index + 1 < starts.count {
            spans[paragraph] = min(spans[paragraph] ?? 1, starts[index + 1] - paragraph)
        }
        headingLevels = levels
        headingSpans = spans
    }

    /// Splits `document` into chapters. An empty document has none.
    static func split(_ document: RichDocument, settings: Settings = Settings()) -> Result {
        ChapterSplitter(document: document, settings: settings).split()
    }

    private func split() -> Result {
        guard !paragraphs.isEmpty else { return Result(chapters: [], toc: [], anchors: [:], title: nil) }
        let rules = HeadingRules(rules: settings.rules, maxTitleLength: settings.maxTitleLength)
        var addedRuns: [ChapterContent.StyleRun] = []
        var stretches: [Stretch]
        var subheadingLevel: Int?

        let counts = headingLevels.values.reduce(into: [Int: Int]()) { $0[$1, default: 0] += 1 }
        let splitLevel = (1...6).first { counts[$0, default: 0] >= 2 }
        if let splitLevel {
            // A heading above that level starts a chapter too once the chapters have begun; before
            // them (the book's title over its front text), it stays in the untitled front.
            let first = headingLevels.filter { $0.value == splitLevel }.keys.min() ?? 0
            let cuts = headingLevels.filter { $0.value == splitLevel || ($0.value < splitLevel && $0.key > first) }.keys.sorted()
            stretches = joiningStackedHeadings(makeStretches(cuts: cuts.map { ($0, 0) }))
            stretches = stretches.flatMap { refine($0, below: splitLevel, rules: rules, addedRuns: &addedRuns) }
            subheadingLevel = headingLevels.values.filter { $0 > splitLevel }.min()
        } else {
            stretches = ruleStretches(in: 0..<paragraphs.count, rules: rules, baseLevel: 0, addedRuns: &addedRuns)
            if stretches.isEmpty { stretches = [untitledStretch(0..<paragraphs.count)] }
        }

        var pieces: [Piece] = []
        for (index, stretch) in stretches.enumerated() {
            let ranges = parts(of: stretch)
            for (part, range) in ranges.enumerated() {
                pieces.append(Piece(range: range, stretch: index, part: part + 1, partCount: ranges.count))
            }
        }
        var result = assemble(pieces, stretches: stretches, addedRuns: addedRuns, subheadingLevel: subheadingLevel)
        result.title = bookTitle(splitLevel: splitLevel, rules: rules)
        return result
    }

    /// `Result.title`.
    private func bookTitle(splitLevel: Int?, rules: HeadingRules) -> String? {
        guard let first = headingLevels.keys.min(), let level = headingLevels[first] else { return nil }
        if let splitLevel {
            guard level < splitLevel else { return nil }
        } else {
            guard level == headingLevels.values.min() else { return nil }
        }
        let title = headingText(first..<(first + (headingSpans[first] ?? 1)))
        guard !title.isEmpty, rules.kind(of: title) == nil else { return nil }
        return title
    }

    // MARK: Stretches

    /// Stretches that start at the given paragraphs (headings, with their TOC levels), and
    /// an untitled one before the first when there is text there.
    private func makeStretches(cuts: [(paragraph: Int, level: Int)], within bounds: Range<Int>? = nil) -> [Stretch] {
        let bounds = bounds ?? 0..<paragraphs.count
        var stretches: [Stretch] = []
        if let first = cuts.first?.paragraph, first > bounds.lowerBound {
            stretches.append(untitledStretch(bounds.lowerBound..<first))
        }
        for (index, cut) in cuts.enumerated() {
            let end = index + 1 < cuts.count ? cuts[index + 1].paragraph : bounds.upperBound
            stretches.append(headedStretch(cut.paragraph..<end, level: cut.level))
        }
        return stretches
    }

    private func untitledStretch(_ paragraphRange: Range<Int>) -> Stretch {
        Stretch(
            range: textRange(of: paragraphRange), paragraphs: paragraphRange, title: "", level: 0, isHeaded: false,
            headingLines: 0)
    }

    /// A stretch under the heading at its first paragraph, which has `headingLines` lines
    /// (by default, as many as that heading covers).
    private func headedStretch(_ paragraphRange: Range<Int>, level: Int, headingLines: Int? = nil) -> Stretch {
        let lines = min(max(headingLines ?? headingSpans[paragraphRange.lowerBound] ?? 1, 1), paragraphRange.count)
        return Stretch(
            range: textRange(of: paragraphRange), paragraphs: paragraphRange,
            title: title(of: paragraphRange, headingLines: lines), level: level, isHeaded: true, headingLines: lines)
    }

    /// The heading's text; for a heading without any (a picture), the start of the first
    /// paragraph after it that has some, so the chapter still has an entry of its own.
    private func title(of paragraphRange: Range<Int>, headingLines: Int) -> String {
        let heading = headingText(paragraphRange.prefix(headingLines))
        guard heading.isEmpty else { return heading }
        for paragraph in paragraphRange.dropFirst(headingLines).prefix(2) {
            let text = RichDocument.title(of: paragraphText(paragraph))
            if !text.isEmpty { return String(text.prefix(settings.maxTitleLength)) }
        }
        return ""
    }

    /// The text of a heading's lines in one line, each line once, up to `maxTitleLines` of
    /// them and as long as what follows the first fits twice TXT's longest heading.
    private func headingText(_ lines: Range<Int>) -> String {
        var parts: [String] = []
        var length = 0
        for paragraph in lines.prefix(Self.maxTitleLines) {
            let line = RichDocument.title(of: paragraphText(paragraph))
            guard !line.isEmpty, line != parts.last else { continue }
            if !parts.isEmpty, length + 1 + line.utf16.count > 2 * settings.maxTitleLength { break }
            length += (parts.isEmpty ? 0 : 1) + line.utf16.count
            parts.append(line)
        }
        return parts.joined(separator: " ")
    }

    /// A chapter's number and its name are often set as two headings of the same level
    /// ("Chapter 1", then "Departure"); cut at each, the first would be a chapter of its
    /// heading alone. Fewer than `contentsListMinimum` stretches in a row that are nothing
    /// but their headings join the stretch after them when its heading is of the same level,
    /// under one title. (More in a row are left as they are: a contents list, or empty
    /// sections.)
    private func joiningStackedHeadings(_ stretches: [Stretch]) -> [Stretch] {
        var result: [Stretch] = []
        var index = 0
        while index < stretches.count {
            let level = headingLevels[stretches[index].paragraphs.lowerBound]
            var end = index
            while end < stretches.count, stretches[end].isHeadingOnly,
                  headingLevels[stretches[end].paragraphs.lowerBound] == level { end += 1 }
            if level != nil, end > index, end - index < Self.contentsListMinimum, end < stretches.count,
               stretches[end].isHeaded, headingLevels[stretches[end].paragraphs.lowerBound] == level {
                let lines = stretches[index...end].reduce(0) { $0 + $1.headingLines }
                result.append(headedStretch(
                    stretches[index].paragraphs.lowerBound..<stretches[end].paragraphs.upperBound,
                    level: stretches[index].level, headingLines: lines))
                index = end + 1
            } else {
                let stop = max(end, index + 1)
                result += stretches[index..<stop]
                index = stop
            }
        }
        return result
    }

    private func textRange(of paragraphRange: Range<Int>) -> Range<Int> {
        paragraphs[paragraphRange.lowerBound].lowerBound..<paragraphs[paragraphRange.upperBound - 1].upperBound
    }

    /// A stretch too long for one chapter, cut at the next heading level inside it, else at
    /// the headings TXT's rules find inside it; one level deeper in the TOC.
    private func refine(
        _ stretch: Stretch, below level: Int, rules: HeadingRules, addedRuns: inout [ChapterContent.StyleRun]
    ) -> [Stretch] {
        guard stretch.range.count > settings.maxChapterLength else { return [stretch] }
        let inner = (stretch.paragraphs.lowerBound + stretch.headingLines)..<stretch.paragraphs.upperBound
        guard !inner.isEmpty else { return [stretch] }
        let deeper = inner.compactMap { paragraph in headingLevels[paragraph].map { (paragraph, $0) } }
            .filter { $0.1 > level }
        let inside: [Stretch]
        if let next = deeper.map(\.1).min() {
            let cuts = deeper.filter { $0.1 == next }.map { ($0.0, stretch.level + 1) }
            inside = joiningStackedHeadings(makeStretches(cuts: cuts, within: inner))
        } else {
            inside = ruleStretches(in: inner, rules: rules, baseLevel: stretch.level + 1, addedRuns: &addedRuns)
        }
        guard inside.contains(where: \.isHeaded) else { return [stretch] }
        // The text before the first inner heading stays with the stretch's own heading.
        var result = inside
        if stretch.isHeaded {
            if let first = result.first, !first.isHeaded {
                result[0] = headedStretch(
                    stretch.paragraphs.lowerBound..<first.paragraphs.upperBound, level: stretch.level,
                    headingLines: stretch.headingLines)
            } else {
                result.insert(
                    headedStretch(
                        stretch.paragraphs.lowerBound..<inner.lowerBound, level: stretch.level, headingLines: stretch.headingLines),
                    at: 0)
            }
        }
        return result
    }

    /// The stretches TXT's rules find among `paragraphRange`, with a heading run added for
    /// each heading that has none; empty when the rules find no heading.
    private func ruleStretches(
        in paragraphRange: Range<Int>, rules: HeadingRules, baseLevel: Int, addedRuns: inout [ChapterContent.StyleRun]
    ) -> [Stretch] {
        var headings: [(paragraph: Int, kind: ChapterRule.Kind, title: String)] = []
        for paragraph in paragraphRange where paragraphs[paragraph].count <= rules.maxTitleLength {
            let text = paragraphText(paragraph)
            guard let kind = rules.kind(of: text) else { continue }
            // Some files print every heading twice; the repeat stays in the chapter as text.
            if let last = headings.last, last.paragraph == paragraph - 1, last.title == text { continue }
            headings.append((paragraph, kind, text))
        }
        guard !headings.isEmpty else { return [] }

        // Two levels only when both kinds of heading exist; a chapter nests once a volume has opened.
        let nested = headings.contains { $0.kind == .volume } && headings.contains { $0.kind == .chapter }
        var insideVolume = false
        let cuts = headings.map { heading -> (Int, Int) in
            if heading.kind == .volume { insideVolume = true }
            return (heading.paragraph, baseLevel + (nested && insideVolume && heading.kind == .chapter ? 1 : 0))
        }
        let stretches = foldContentsLists(makeStretches(cuts: cuts, within: paragraphRange))
        for stretch in stretches where stretch.isHeaded && headingLevels[stretch.paragraphs.lowerBound] == nil {
            addedRuns.append(.init(
                range: paragraphs[stretch.paragraphs.lowerBound], kind: .heading(level: min(stretch.level + 1, 6))))
        }
        return stretches
    }

    /// Many books open with "目录" and every chapter title. Cut at, each title would be a
    /// chapter of its own heading alone: a run of such stretches becomes one untitled contents
    /// list, joined to the untitled text before it (TXT's rule).
    private func foldContentsLists(_ stretches: [Stretch]) -> [Stretch] {
        var folded: [Stretch] = []
        var index = 0
        while index < stretches.count {
            var end = index
            while end < stretches.count, stretches[end].isHeaded, stretches[end].paragraphs.count == 1 { end += 1 }
            guard end - index >= Self.contentsListMinimum else {
                let stop = max(end, index + 1)
                folded += stretches[index..<stop]
                index = stop
                continue
            }
            var first = stretches[index].paragraphs.lowerBound
            if let front = folded.last, !front.isHeaded, !front.isContentsList {
                first = front.paragraphs.lowerBound
                folded.removeLast()
            }
            var list = untitledStretch(first..<stretches[end - 1].paragraphs.upperBound)
            list.isContentsList = true
            folded.append(list)
            index = end
        }
        return folded
    }

    // MARK: Parts

    /// The stretch as one chapter, or cut into parts of about `splitLength` at paragraph
    /// boundaries when it is longer than `maxChapterLength`. A part holds whole paragraphs
    /// up to that size, a remainder under a quarter of it joins the last part, and a single
    /// paragraph longer than a whole chapter is itself cut, after a sentence end where
    /// possible.
    private func parts(of stretch: Stretch) -> [Range<Int>] {
        guard stretch.range.count > settings.maxChapterLength else { return [stretch.range] }
        let splitLength = max(1, settings.splitLength)
        var parts: [Range<Int>] = []
        var current: Range<Int>?
        for paragraph in paragraphs[stretch.paragraphs] {
            if paragraph.count > max(splitLength, settings.maxChapterLength) {
                if let open = current { parts.append(open) }
                current = nil
                parts += pieces(of: paragraph, length: splitLength)
            } else if let open = current, open.count + 1 + paragraph.count <= splitLength {
                current = open.lowerBound..<paragraph.upperBound
            } else {
                if let open = current { parts.append(open) }
                current = paragraph
            }
        }
        if let open = current { parts.append(open) }
        // Do not leave a sliver at the end.
        if parts.count > 1, let last = parts.last, last.count < splitLength / 4 {
            parts.removeLast()
            parts[parts.count - 1] = parts[parts.count - 1].lowerBound..<last.upperBound
        }
        return parts
    }

    /// A paragraph cut into pieces of at most `length` UTF-16 units: after the last sentence
    /// end in the second half of each, else at the limit (never inside a surrogate pair).
    private func pieces(of paragraph: Range<Int>, length: Int) -> [Range<Int>] {
        var pieces: [Range<Int>] = []
        var start = paragraph.lowerBound
        while paragraph.upperBound - start > length {
            let limit = start + length
            var cut = limit
            var index = limit
            while index > start + length / 2 {
                if Self.isSentenceEnd(units[index - 1]) { cut = index; break }
                index -= 1
            }
            if cut == limit, UTF16.isLeadSurrogate(units[cut - 1]) { cut -= 1 }
            guard cut > start else { break }
            pieces.append(trimmed(start..<cut))
            start = cut
            while start < paragraph.upperBound, units[start] == 0x20 { start += 1 }
        }
        if start < paragraph.upperBound { pieces.append(start..<paragraph.upperBound) }
        return pieces.filter { !$0.isEmpty }
    }

    private static func isSentenceEnd(_ unit: UInt16) -> Bool {
        unit == 0x2E || unit == 0x21 || unit == 0x3F || unit == 0x3002 || unit == 0xFF01 || unit == 0xFF1F
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, units[lower] == 0x20 || units[lower] == 0x0A { lower += 1 }
        while upper > lower, units[upper - 1] == 0x20 || units[upper - 1] == 0x0A { upper -= 1 }
        return lower..<upper
    }

    // MARK: Chapters

    private func assemble(
        _ pieces: [Piece], stretches: [Stretch], addedRuns: [ChapterContent.StyleRun], subheadingLevel: Int?
    ) -> Result {
        var runsPerPiece = [[ChapterContent.StyleRun]](repeating: [], count: pieces.count)
        for run in document.styleRuns + addedRuns {
            forEachPiece(of: pieces, overlapping: run.range) { index, piece in
                let lower = max(run.range.lowerBound, piece.range.lowerBound)
                let upper = min(run.range.upperBound, piece.range.upperBound)
                runsPerPiece[index].append(.init(
                    range: (lower - piece.range.lowerBound)..<(upper - piece.range.lowerBound), kind: run.kind))
            }
        }
        var attachmentsPerPiece = [[ChapterContent.Attachment]](repeating: [], count: pieces.count)
        for attachment in document.attachments {
            let offset = attachment.utf16Offset
            forEachPiece(of: pieces, overlapping: offset..<(offset + 1)) { index, piece in
                var moved = attachment
                moved.utf16Offset = offset - piece.range.lowerBound
                attachmentsPerPiece[index].append(moved)
            }
        }

        var chapters: [ChapterContent] = []
        var toc: [TOCEntry] = []
        for (index, piece) in pieces.enumerated() {
            let stretch = stretches[piece.stretch]
            let text = String(decoding: units[piece.range], as: UTF16.self)
            let runs = Self.withoutBookStyleInHeadings(
                ChapterContent.StyleRun.stored(runsPerPiece[index], in: text), in: text)
            let isFrontMatter = stretch.isContentsList
                || (!stretch.isHeaded && piece.stretch == 0 && piece.partCount == 1 && pieces.count > 1
                    && piece.range.count <= Self.frontMatterMaxLength)
            chapters.append(ChapterContent(
                title: stretch.title, text: text, styleRuns: runs, attachments: attachmentsPerPiece[index],
                isFrontMatter: isFrontMatter))

            if !stretch.title.isEmpty {
                if piece.part == 1 { toc.append(TOCEntry(title: stretch.title, level: stretch.level, chapterIndex: index)) }
            } else {
                toc.append(TOCEntry(title: "", level: 0, chapterIndex: index))
            }
            // Headings one level down that start no chapter of their own get entries inside it.
            if let subheadingLevel, piece.partCount == 1 {
                for paragraph in stretch.paragraphs.dropFirst(stretch.headingLines)
                where headingLevels[paragraph] == subheadingLevel {
                    let title = headingText(paragraph..<min(paragraph + (headingSpans[paragraph] ?? 1), stretch.paragraphs.upperBound))
                    guard !title.isEmpty else { continue }
                    toc.append(TOCEntry(
                        title: title, level: stretch.level + 1, chapterIndex: index,
                        utf16Offset: paragraphs[paragraph].lowerBound - piece.range.lowerBound))
                }
            }
        }
        return Result(chapters: chapters, toc: toc, anchors: anchorPositions(pieces), title: nil)
    }

    /// Calls `body` for every piece that `range` overlaps, found by binary search.
    private func forEachPiece(of pieces: [Piece], overlapping range: Range<Int>, _ body: (Int, Piece) -> Void) {
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            if pieces[middle].range.upperBound <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        var index = low
        while index < pieces.count, pieces[index].range.lowerBound < range.upperBound {
            if pieces[index].range.overlaps(range) { body(index, pieces[index]) }
            index += 1
        }
    }

    /// Each anchor in the chapter that holds its offset; one between two chapters goes to the
    /// start of the next.
    private func anchorPositions(_ pieces: [Piece]) -> [String: TextPosition] {
        guard !pieces.isEmpty else { return [:] }
        var positions: [String: TextPosition] = [:]
        for (id, offset) in document.anchors {
            var low = 0, high = pieces.count
            while low < high {
                let middle = (low + high) / 2
                if pieces[middle].range.upperBound <= offset { low = middle + 1 } else { high = middle }
            }
            if low < pieces.count {
                let piece = pieces[low].range
                positions[id] = TextPosition(chapterIndex: low, utf16Offset: max(0, offset - piece.lowerBound))
            } else {
                let last = pieces.count - 1
                positions[id] = TextPosition(chapterIndex: last, utf16Offset: pieces[last].range.count)
            }
        }
        return positions
    }

    /// Headings have the reader's own size and weight: the book's own size, bold or italic
    /// (decision 70) inside one is dropped. The EPUB converter makes none in its headings;
    /// this also clears the paragraphs that became headings here.
    private static func withoutBookStyleInHeadings(_ runs: [ChapterContent.StyleRun], in text: String) -> [ChapterContent.StyleRun] {
        let units = Array(text.utf16)
        // With the line breaks around them, so what is left of a run starts and ends on text.
        let headings = runs.compactMap { run -> Range<Int>? in
            guard case .heading = run.kind else { return nil }
            let lower = run.range.lowerBound > 0 && units[run.range.lowerBound - 1] == 0x0A ? run.range.lowerBound - 1 : run.range.lowerBound
            let upper = run.range.upperBound < units.count && units[run.range.upperBound] == 0x0A ? run.range.upperBound + 1 : run.range.upperBound
            return lower..<upper
        }
        guard !headings.isEmpty else { return runs }
        return runs.flatMap { run -> [ChapterContent.StyleRun] in
            switch run.kind {
            case .textScale, .bold, .italic: break
            default: return [run]
            }
            var pieces = [run.range]
            for heading in headings where heading.overlaps(run.range) {
                pieces = pieces.flatMap { piece -> [Range<Int>] in
                    guard piece.overlaps(heading) else { return [piece] }
                    let before = piece.lowerBound..<max(piece.lowerBound, heading.lowerBound)
                    let after = min(heading.upperBound, piece.upperBound)..<piece.upperBound
                    return [before, after].filter { !$0.isEmpty }
                }
            }
            return pieces.map { ChapterContent.StyleRun(range: $0, kind: run.kind) }
        }
    }

    // MARK: Paragraphs

    private func paragraphText(_ index: Int) -> String {
        String(decoding: units[paragraphs[index]], as: UTF16.self)
    }

    /// The paragraph that holds `offset` (the one after it when the offset is a separator).
    private static func index(of offset: Int, in paragraphs: [Range<Int>]) -> Int? {
        var low = 0, high = paragraphs.count
        while low < high {
            let middle = (low + high) / 2
            if paragraphs[middle].upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low < paragraphs.count ? low : nil
    }
}
