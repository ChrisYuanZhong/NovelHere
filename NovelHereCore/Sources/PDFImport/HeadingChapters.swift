import CoreModel
import Foundation
import TXTImport

/// Chapters of a PDF without an outline, found the way a TXT book's are (PLAN 4.2): a
/// chapter starts at every paragraph of at most `ChapterCut.maxTitleLength` that a TXT
/// chapter rule matches (`ChapterRule.defaults`), a stretch longer than
/// `ChapterCut.maxChapterLength` is cut at paragraph ends into parts of about
/// `ChapterCut.splitLength`, untitled text (before the first heading, or a whole book
/// without headings) gets untitled parts, and `ChapterCut.contentsListMinimum` or more
/// headings in a row with nothing between them (a printed contents page) are one untitled
/// front-matter stretch. The sizes are TXT's, so the integrator can treat the parts as it
/// treats a TXT book's (`TXTBook.continuations(chapterCount:toc:)`).
struct HeadingChapters {
    struct Span: Sendable, Equatable {
        /// Paragraph indices, end exclusive.
        var start: Int
        var end: Int
        /// The heading paragraph, or "" for text before the first heading and for a contents list.
        var title: String
        var level: Int
        /// 1-based position among the parts a long stretch was cut into.
        var part: Int
        var partCount: Int
        /// The heading paragraph this part starts with (first parts only).
        var headingParagraph: Int?
        /// UTF-16 length of the part's text (paragraphs joined by "\n").
        var length: Int
        var isContentsList = false
        fileprivate var kind: ChapterRule.Kind?
    }

    private struct Stretch {
        var title: String
        var kind: ChapterRule.Kind?
        var headingParagraph: Int?
        var start: Int
        var end: Int
        var paragraphCount = 0
        var parts: [(start: Int, length: Int)] = []
    }

    static let standard = HeadingChapters()

    private let matchers: [(expression: NSRegularExpression, kind: ChapterRule.Kind)]

    init(rules: [ChapterRule] = ChapterRule.defaults) {
        matchers = rules.compactMap { rule in
            guard rule.isEnabled, let expression = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (expression, rule.kind)
        }
    }

    func kind(of text: String) -> ChapterRule.Kind? {
        let length = text.utf16.count
        guard length <= ChapterCut.maxTitleLength else { return nil }
        let range = NSRange(location: 0, length: length)
        return matchers.first { $0.expression.firstMatch(in: text, range: range) != nil }?.kind
    }

    // Scans frequently lose dot leaders and attach the page number to the title.
    // Require a cluster of references, never discard a heading just for ending in a digit.
    // Keep the original paragraphs (including offsets) for reading and search.
    static func printedContents(in rows: [PDFParagraph]) -> IndexSet {
        var excluded = IndexSet()
        var marker: Int?
        var references: [Int] = []
        var numberedRows = 0
        func finish() {
            if let first = references.first, let last = references.last,
               references.count >= 3, marker != nil || numberedRows >= 3 || (excluded.last.map { first - $0 <= 2 } ?? false),
               references.count * 4 >= last - first + 1 {
                excluded.insert(integersIn: (marker ?? first)...last)
            }
            references.removeAll(keepingCapacity: true)
            numberedRows = 0
            marker = nil
        }
        for (i, row) in rows.enumerated() {
            let line = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if row.length <= 40, ["目录", "目錄", "目次", "contents", "tableofcontents", "sommaire", "inhalt", "índice", "indice"]
                .contains(line.lowercased().filter { !$0.isWhitespace }) {
                finish()
                marker = i
                continue
            }
            if row.length > 100 || line.last.map({ "。！？!?；;.".contains($0) }) == true {
                finish()
                continue
            }
            guard line.last?.isNumber == true, line.contains(where: \.isLetter),
                  line.reversed().drop(while: \.isNumber).contains(where: \.isNumber) || marker != nil || line.contains("..")
                    || excluded.last.map({ i - $0 <= 4 }) == true else { continue }
            if let last = references.last, i - last > 16 { finish() }
            references.append(i)
            if line.first?.isNumber == true || line.contains("..") || line.contains("…") || line.contains("•")
                || line.contains("··") || Self.standard.kind(of: line) != nil { numberedRows += 1 }
        }
        finish()
        return excluded
    }

    func spans(of paragraphs: [PDFParagraph], excluding printedContents: IndexSet = []) -> [Span] {
        var spans: [Span] = []
        var stretch: Stretch?

        func close() {
            guard let finished = stretch else { return }
            stretch = nil
            var parts = finished.parts
            let total = parts.reduce(0) { $0 + $1.length } + parts.count - 1
            if total <= ChapterCut.maxChapterLength {
                parts = [(finished.start, total)]
            } else if parts.count > 1, let last = parts.last, last.length < ChapterCut.splitLength / 4 {
                // No sliver at the end.
                parts.removeLast()
                parts[parts.count - 1].length += 1 + last.length
            }
            for (index, part) in parts.enumerated() {
                let end = index + 1 < parts.count ? parts[index + 1].start : finished.end
                spans.append(Span(
                    start: part.start, end: end, title: finished.title, level: 0, part: index + 1, partCount: parts.count,
                    headingParagraph: index == 0 ? finished.headingParagraph : nil, length: part.length,
                    kind: finished.kind))
            }
        }

        for (index, paragraph) in paragraphs.enumerated() {
            if !printedContents.contains(index), let kind = kind(of: paragraph.text) {
                // Some books print every heading twice; the repeat stays in the chapter as text.
                let repeats = stretch.map { $0.paragraphCount == 1 && $0.kind != nil && $0.title == paragraph.text } ?? false
                if !repeats {
                    close()
                    stretch = Stretch(title: paragraph.text, kind: kind, headingParagraph: index, start: index, end: index)
                }
            }
            var current = stretch ?? Stretch(title: "", kind: nil, headingParagraph: nil, start: index, end: index)
            if let last = current.parts.indices.last, current.parts[last].length + 1 + paragraph.length <= ChapterCut.splitLength {
                current.parts[last].length += 1 + paragraph.length
            } else {
                current.parts.append((index, paragraph.length))
            }
            current.paragraphCount += 1
            current.end = index + 1
            stretch = current
        }
        close()
        spans = Self.foldingContentsLists(spans, paragraphs: paragraphs)

        // Two levels only when both kinds of heading exist; a chapter nests once a volume has opened.
        let nested = spans.contains { $0.kind == .volume } && spans.contains { $0.kind == .chapter }
        var insideVolume = false
        for index in spans.indices {
            if spans[index].kind == .volume { insideVolume = true }
            spans[index].level = nested && insideVolume && spans[index].kind == .chapter ? 1 : 0
        }
        return spans
    }

    /// A run of headings with no text between them (a printed contents page) becomes one
    /// untitled stretch, joined to the untitled text before it.
    private static func foldingContentsLists(_ spans: [Span], paragraphs: [PDFParagraph]) -> [Span] {
        func isBareHeading(_ span: Span) -> Bool {
            span.kind != nil && span.partCount == 1 && span.end - span.start == 1
        }
        var folded: [Span] = []
        var index = 0
        while index < spans.count {
            var end = index
            while end < spans.count, isBareHeading(spans[end]) { end += 1 }
            guard end - index >= ChapterCut.contentsListMinimum else {
                let stop = max(end, index + 1)
                folded += spans[index..<stop]
                index = stop
                continue
            }
            var list = Span(
                start: spans[index].start, end: spans[end - 1].end, title: "", level: 0, part: 1, partCount: 1,
                headingParagraph: nil, length: spans[index..<end].reduce(0) { $0 + $1.length } + (end - index - 1),
                isContentsList: true, kind: nil)
            if let front = folded.last, front.title.isEmpty, front.partCount == 1 {
                list.start = front.start
                list.length += front.length + 1
                folded.removeLast()
            }
            folded.append(list)
            index = end
        }
        return folded
    }
}
