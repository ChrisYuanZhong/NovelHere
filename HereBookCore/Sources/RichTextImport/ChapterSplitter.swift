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
/// boundaries, as TXT does (TXT's sizes, `ChapterCut`, unless the settings say others).
/// The table of contents follows TXT's convention, so
/// `TXTBook.continuations(chapterCount:toc:)` tells the parts apart: the first part of a
/// headed stretch has a titled entry, its later parts none, and every part of untitled text
/// an untitled one. A heading's title is its text in one line: a heading set on two lines
/// (or two stacked headings) gives "Chapter 1 Departure", and leaves out the references to
/// notes in it.
///
/// The document's notes (`RichDocument.notes`) follow the chapter that holds their first
/// reference, as DOCX's do (`DOCXRenderer`): after a short rule
/// (`ChapterContent.notesSeparator`), each opening with its "[n]" raised, all in smaller
/// type (`ChapterContent.notesScale`) and unindented, in the order of their numbers. A
/// chapter cut into parts has them after its last part: the scrolling reader joins the
/// parts into one chapter, and the notes come at its end, as listening reaches them,
/// rather than between two parts of the text. The chapters are cut before
/// the notes are added, so notes never move a chapter's or a part's boundaries, and a
/// chapter without notes has the text it would have without any. Notes longer than a
/// chapter may be (`maxChapterLength`) are themselves cut into parts of about
/// `splitLength` at paragraph boundaries (the rule always in the first, with the start of
/// the first note), which follow as further parts of the chapter (no contents entry under a
/// titled chapter, an untitled one each under untitled text).
struct ChapterSplitter {
    struct Settings: Sendable {
        var rules: [ChapterRule] = ChapterRule.defaults
        /// TXT's longest heading line.
        var maxTitleLength = ChapterCut.maxTitleLength
        /// TXT's part size.
        var splitLength = ChapterCut.splitLength
        /// TXT's longest chapter before it is cut into parts.
        var maxChapterLength = ChapterCut.maxChapterLength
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
    /// The text of every reference to a note ("[n]"), in order: titles leave them out.
    private let references: [Range<Int>]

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
        references = document.notes.flatMap(\.references).filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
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
        var result = assemble(
            pieces, stretches: stretches, addedRuns: addedRuns, subheadingLevel: subheadingLevel, notes: notesByStretch(pieces))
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
    /// heading alone. Fewer than `ChapterCut.contentsListMinimum` stretches in a row that
    /// are nothing but their headings join the stretch after them when its heading is of the
    /// same level, under one title. (More in a row are left as they are: a contents list, or
    /// empty sections.)
    private func joiningStackedHeadings(_ stretches: [Stretch]) -> [Stretch] {
        var result: [Stretch] = []
        var index = 0
        while index < stretches.count {
            let level = headingLevels[stretches[index].paragraphs.lowerBound]
            var end = index
            while end < stretches.count, stretches[end].isHeadingOnly,
                  headingLevels[stretches[end].paragraphs.lowerBound] == level { end += 1 }
            if level != nil, end > index, end - index < ChapterCut.contentsListMinimum, end < stretches.count,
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
    /// chapter of its own heading alone: a run of such stretches
    /// (`ChapterCut.contentsListMinimum` or more) becomes one untitled contents list, joined
    /// to the untitled text before it (TXT's rule).
    private func foldContentsLists(_ stretches: [Stretch]) -> [Stretch] {
        var folded: [Stretch] = []
        var index = 0
        while index < stretches.count {
            var end = index
            while end < stretches.count, stretches[end].isHeaded, stretches[end].paragraphs.count == 1 { end += 1 }
            // A volume heading right before the chapter heading that has the first text opens
            // the first volume (its chapters are a level down): it is not the list's last line.
            if end > index, end < stretches.count, stretches[end].isHeaded, stretches[end - 1].level < stretches[end].level {
                end -= 1
            }
            guard end - index >= ChapterCut.contentsListMinimum else {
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
    /// up to that size; a part under a quarter of it takes the next paragraph whatever its
    /// length (as DOCX's do: a heading never stands alone as a part), the first piece of one
    /// that is cut; a remainder under a quarter of it joins the last part; and a single
    /// paragraph longer than a whole chapter is itself cut, after a sentence end where
    /// possible.
    private func parts(of stretch: Stretch) -> [Range<Int>] {
        guard stretch.range.count > settings.maxChapterLength else { return [stretch.range] }
        return Self.parts(of: paragraphs[stretch.paragraphs], in: units, settings: settings)
    }

    /// `paragraphs` of `units` (in order) cut into parts as `parts(of:)` describes.
    private static func parts(
        of paragraphs: some Collection<Range<Int>>, in units: [UInt16], settings: Settings
    ) -> [Range<Int>] {
        let splitLength = max(1, settings.splitLength)
        var parts: [Range<Int>] = []
        var current: Range<Int>?
        for paragraph in paragraphs {
            if paragraph.count > max(splitLength, settings.maxChapterLength) {
                var cut = pieces(of: paragraph, length: splitLength, in: units)
                if let open = current {
                    if open.count < splitLength / 4, let first = cut.first {
                        cut[0] = open.lowerBound..<first.upperBound
                    } else {
                        parts.append(open)
                    }
                }
                current = nil
                parts += cut
            } else if let open = current,
                      open.count + 1 + paragraph.count <= splitLength || open.count < splitLength / 4 {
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
    private static func pieces(of paragraph: Range<Int>, length: Int, in units: [UInt16]) -> [Range<Int>] {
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
            pieces.append(trimmed(start..<cut, in: units))
            start = cut
            while start < paragraph.upperBound, units[start] == 0x20 { start += 1 }
        }
        if start < paragraph.upperBound { pieces.append(start..<paragraph.upperBound) }
        return pieces.filter { !$0.isEmpty }
    }

    private static func isSentenceEnd(_ unit: UInt16) -> Bool {
        unit == 0x2E || unit == 0x21 || unit == 0x3F || unit == 0x3002 || unit == 0xFF01 || unit == 0xFF1F
    }

    private static func trimmed(_ range: Range<Int>, in units: [UInt16]) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, units[lower] == 0x20 || units[lower] == 0x0A { lower += 1 }
        while upper > lower, units[upper - 1] == 0x20 || units[upper - 1] == 0x0A { upper -= 1 }
        return lower..<upper
    }

    // MARK: Chapters

    /// A chapter's text before it is stored: runs and attachments relative to its start.
    private struct Slice {
        var text: String
        var runs: [ChapterContent.StyleRun]
        var attachments: [ChapterContent.Attachment]

        /// `other` after this text, in a paragraph of its own.
        mutating func append(_ other: Slice) {
            let shift = text.utf16.count + 1
            text += "\n" + other.text
            runs += other.runs.map { .init(range: ($0.range.lowerBound + shift)..<($0.range.upperBound + shift), kind: $0.kind) }
            attachments += other.attachments.map {
                var moved = $0
                moved.utf16Offset += shift
                return moved
            }
        }
    }

    private func assemble(
        _ pieces: [Piece], stretches: [Stretch], addedRuns: [ChapterContent.StyleRun], subheadingLevel: Int?,
        notes: [Int: [RichDocument.Note]]
    ) -> Result {
        let slices = Self.slices(
            of: units, runs: document.styleRuns + addedRuns, attachments: document.attachments, at: pieces.map(\.range))

        var chapters: [ChapterContent] = []
        var toc: [TOCEntry] = []
        /// Piece index -> chapter index: notes cut into parts of their own are chapters too.
        var chapterIndices: [Int] = []
        chapterIndices.reserveCapacity(pieces.count)
        for (index, piece) in pieces.enumerated() {
            let stretch = stretches[piece.stretch]
            let chapterIndex = chapters.count
            chapterIndices.append(chapterIndex)
            var slice = slices[index]
            var notesParts: [Slice] = []
            if piece.part == piece.partCount, let stretchNotes = notes[piece.stretch], !stretchNotes.isEmpty {
                let section = Self.notesSection(stretchNotes)
                if section.text.utf16.count <= settings.maxChapterLength {
                    slice.append(section)
                } else {
                    notesParts = Self.parts(of: section, settings: settings)
                }
            }
            let isFrontMatter = stretch.isContentsList
                || (!stretch.isHeaded && piece.stretch == 0 && piece.partCount == 1 && pieces.count > 1
                    && piece.range.count <= ChapterCut.frontMatterMaxLength)
            chapters.append(Self.chapter(slice, title: stretch.title, isFrontMatter: isFrontMatter))

            if !stretch.title.isEmpty {
                if piece.part == 1 { toc.append(TOCEntry(title: stretch.title, level: stretch.level, chapterIndex: chapterIndex)) }
            } else {
                toc.append(TOCEntry(title: "", level: 0, chapterIndex: chapterIndex))
            }
            // Headings one level down that start no chapter of their own get entries inside it.
            if let subheadingLevel, piece.partCount == 1 {
                for paragraph in stretch.paragraphs.dropFirst(stretch.headingLines)
                where headingLevels[paragraph] == subheadingLevel {
                    let title = headingText(paragraph..<min(paragraph + (headingSpans[paragraph] ?? 1), stretch.paragraphs.upperBound))
                    guard !title.isEmpty else { continue }
                    toc.append(TOCEntry(
                        title: title, level: stretch.level + 1, chapterIndex: chapterIndex,
                        utf16Offset: paragraphs[paragraph].lowerBound - piece.range.lowerBound))
                }
            }
            // Later parts of the chapter: under untitled text, each has an untitled entry.
            for part in notesParts {
                if stretch.title.isEmpty { toc.append(TOCEntry(title: "", level: 0, chapterIndex: chapters.count)) }
                chapters.append(Self.chapter(part, title: stretch.title, isFrontMatter: isFrontMatter))
            }
        }
        return Result(
            chapters: chapters, toc: toc, anchors: anchorPositions(pieces, chapterIndices: chapterIndices), title: nil)
    }

    private static func chapter(_ slice: Slice, title: String, isFrontMatter: Bool) -> ChapterContent {
        let runs = withoutBookStyleInHeadings(ChapterContent.StyleRun.stored(slice.runs, in: slice.text), in: slice.text)
        return ChapterContent(
            title: title, text: slice.text, styleRuns: runs, attachments: slice.attachments, isFrontMatter: isFrontMatter)
    }

    /// The text of `units` at each of `ranges` (in order, none overlapping another), with
    /// the runs and attachments that fall in it.
    private static func slices(
        of units: [UInt16], runs: [ChapterContent.StyleRun], attachments: [ChapterContent.Attachment], at ranges: [Range<Int>]
    ) -> [Slice] {
        var runsPerRange = [[ChapterContent.StyleRun]](repeating: [], count: ranges.count)
        for run in runs {
            forEachRange(of: ranges, overlapping: run.range) { index, range in
                let lower = max(run.range.lowerBound, range.lowerBound)
                let upper = min(run.range.upperBound, range.upperBound)
                runsPerRange[index].append(.init(range: (lower - range.lowerBound)..<(upper - range.lowerBound), kind: run.kind))
            }
        }
        var attachmentsPerRange = [[ChapterContent.Attachment]](repeating: [], count: ranges.count)
        for attachment in attachments {
            let offset = attachment.utf16Offset
            forEachRange(of: ranges, overlapping: offset..<(offset + 1)) { index, range in
                var moved = attachment
                moved.utf16Offset = offset - range.lowerBound
                attachmentsPerRange[index].append(moved)
            }
        }
        return ranges.indices.map { index in
            Slice(
                text: String(decoding: units[ranges[index]], as: UTF16.self), runs: runsPerRange[index],
                attachments: attachmentsPerRange[index])
        }
    }

    /// Calls `body` for every range of `ranges` that `range` overlaps, found by binary search.
    private static func forEachRange(of ranges: [Range<Int>], overlapping range: Range<Int>, _ body: (Int, Range<Int>) -> Void) {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound <= range.lowerBound { low = middle + 1 } else { high = middle }
        }
        var index = low
        while index < ranges.count, ranges[index].lowerBound < range.upperBound {
            if ranges[index].overlaps(range) { body(index, ranges[index]) }
            index += 1
        }
    }

    /// The piece that holds `offset`: the one after it when the offset falls between two,
    /// the last when it is past them all.
    private static func pieceIndex(holding offset: Int, in pieces: [Piece]) -> Int {
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            if pieces[middle].range.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return min(low, pieces.count - 1)
    }

    /// Each anchor in the chapter that holds its offset; one between two chapters goes to the
    /// start of the next.
    private func anchorPositions(_ pieces: [Piece], chapterIndices: [Int]) -> [String: TextPosition] {
        guard !pieces.isEmpty else { return [:] }
        var positions: [String: TextPosition] = [:]
        for (id, offset) in document.anchors {
            let index = Self.pieceIndex(holding: offset, in: pieces)
            let piece = pieces[index].range
            positions[id] = TextPosition(
                chapterIndex: chapterIndices[index], utf16Offset: min(max(0, offset - piece.lowerBound), piece.count))
        }
        return positions
    }

    // MARK: Notes

    /// Stretch index -> the notes that follow it, in the order of their numbers: each note
    /// with the stretch that holds its first reference. Notes without a reference are left out.
    private func notesByStretch(_ pieces: [Piece]) -> [Int: [RichDocument.Note]] {
        guard !document.notes.isEmpty, !pieces.isEmpty else { return [:] }
        var notes: [Int: [RichDocument.Note]] = [:]
        for note in document.notes {
            guard let first = note.references.map(\.lowerBound).min() else { continue }
            notes[pieces[Self.pieceIndex(holding: first, in: pieces)].stretch, default: []].append(note)
        }
        for stretch in notes.keys { notes[stretch]?.sort { $0.number < $1.number } }
        return notes
    }

    /// The notes as they follow a chapter: `ChapterContent.notesSeparator`, then each note's
    /// text, its first paragraph opening with its "[n]" raised; all at
    /// `ChapterContent.notesScale`, unindented. Of a note's own runs, headings (which would
    /// be taken for the chapter's) and sizes (the notes have theirs) are left out.
    private static func notesSection(_ notes: [RichDocument.Note]) -> Slice {
        var builder = ChapterTextBuilder()
        builder.append(ChapterContent.notesSeparator)
        for note in notes {
            builder.breakParagraph()
            let label = builder.rawLength
            builder.append(RichDocument.noteLabel(note.number))
            builder.addRun(.superscript, from: label)
            builder.append(" ")
            // The body is a builder's normalized text: each U+FFFC is one of its attachments,
            // which the builder writes again, so its offsets stay the body's.
            let base = builder.rawLength
            let units = Array(note.body.text.utf16)
            var copied = 0
            for attachment in note.body.attachments.sorted(by: { $0.utf16Offset < $1.utf16Offset })
            where attachment.utf16Offset >= copied && attachment.utf16Offset < units.count && units[attachment.utf16Offset] == 0xFFFC {
                builder.append(String(decoding: units[copied..<attachment.utf16Offset], as: UTF16.self))
                builder.appendAttachment(resourceName: attachment.resourceName, altText: attachment.altText)
                copied = attachment.utf16Offset + 1
            }
            builder.append(String(decoding: units[copied...], as: UTF16.self))
            for run in note.body.styleRuns {
                switch run.kind {
                case .heading, .textScale: continue
                default: builder.addRun(run.kind, range: (base + run.range.lowerBound)..<(base + run.range.upperBound))
                }
            }
        }
        builder.addRun(.textScale(ChapterContent.notesScale), range: 0..<builder.rawLength)
        builder.addRun(.noIndent, range: 0..<builder.rawLength)
        let finished = builder.finish()
        return Slice(text: finished.text, runs: finished.styleRuns, attachments: finished.attachments)
    }

    /// Notes too long for one chapter, cut into parts of about `splitLength` at paragraph
    /// boundaries, as `parts(of:)` cuts a long chapter. The rule is cut as one paragraph with
    /// the first note's first: it opens that paragraph's part (or its first piece), and never
    /// makes a part of nothing but itself.
    private static func parts(of section: Slice, settings: Settings) -> [Slice] {
        let units = Array(section.text.utf16)
        var paragraphs: [Range<Int>] = []
        var start = 0
        for index in 0...units.count where index == units.count || units[index] == 0x0A {
            if index > start { paragraphs.append(start..<index) }
            start = index + 1
        }
        if paragraphs.count > 1 {
            paragraphs[1] = paragraphs[0].lowerBound..<paragraphs[1].upperBound
            paragraphs.removeFirst()
        }
        let ranges = parts(of: paragraphs, in: units, settings: settings)
        return slices(of: units, runs: section.runs, attachments: section.attachments, at: ranges)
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

    /// A paragraph's text, without the references to notes in it.
    private func paragraphText(_ index: Int) -> String {
        let paragraph = paragraphs[index]
        var low = 0, high = references.count
        while low < high {
            let middle = (low + high) / 2
            if references[middle].upperBound <= paragraph.lowerBound { low = middle + 1 } else { high = middle }
        }
        guard low < references.count, references[low].lowerBound < paragraph.upperBound else {
            return String(decoding: units[paragraph], as: UTF16.self)
        }
        var text: [UInt16] = []
        var copied = paragraph.lowerBound
        while low < references.count, references[low].lowerBound < paragraph.upperBound {
            let reference = references[low]
            if reference.lowerBound > copied { text += units[copied..<reference.lowerBound] }
            copied = max(copied, min(reference.upperBound, paragraph.upperBound))
            low += 1
        }
        if copied < paragraph.upperBound { text += units[copied..<paragraph.upperBound] }
        return String(decoding: text, as: UTF16.self)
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
