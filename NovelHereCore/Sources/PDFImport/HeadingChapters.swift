import CoreModel
import Foundation
import TXTImport

/// Chapters of a PDF without an outline, found the way a TXT book's are (PLAN 4.2): a
/// chapter starts at every paragraph of at most `ChapterCut.maxTitleLength` that a TXT
/// chapter rule matches (`ChapterRule.defaults`), a stretch longer than
/// `ChapterCut.maxChapterLength` is cut at paragraph ends into parts of about
/// `ChapterCut.splitLength`, untitled text (before the first heading, or a whole book
/// without headings) gets untitled parts, and `ChapterCut.contentsListMinimum` or more
/// headings in a row with nothing between them (a printed contents page) are one named
/// front-matter stretch. The sizes are TXT's, so the integrator can treat the parts as it
/// treats a TXT book's (`TXTBook.continuations(chapterCount:toc:)`).
struct HeadingChapters {
    struct Span: Sendable, Equatable {
        /// Paragraph indices, end exclusive.
        var start: Int
        var end: Int
        /// The heading paragraph, or "" for text before the first heading.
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
        guard length <= ChapterCut.maxTitleLength, !text.contains("。") else { return nil }
        let range = NSRange(location: 0, length: length)
        return matchers.first { $0.expression.firstMatch(in: text, range: range) != nil }?.kind
    }

    func spans(of paragraphs: [PDFParagraph], printed: PrintedContents) -> [Span] {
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
                    isContentsList: printed.titles[finished.start] != nil, kind: finished.kind))
            }
        }

        for (index, paragraph) in paragraphs.enumerated() {
            if let title = printed.titles[index] {
                close()
                stretch = Stretch(title: title, kind: nil, headingParagraph: PrintedContents.isCaption(paragraph.text) ? index : nil,
                                  start: index, end: index)
            } else if case .heading(let title, 0) = paragraph.printedLink {
                close()
                stretch = Stretch(title: title, kind: .chapter, headingParagraph: index, start: index, end: index)
            } else if paragraph.printedLink == nil, !printed.rows.contains(index), let kind = kind(of: paragraph.text) {
                // Some books print every heading twice; the repeat stays in the chapter as text.
                let repeats = stretch.map { current in
                    if current.paragraphCount == 1 && current.kind != nil && current.title == paragraph.text { return true }
                    guard paragraph.scannedHeading, current.kind != nil else { return false }
                    let title = PrintedLinks.Title(paragraph.text)
                    return title.repeats(PrintedLinks.Title(current.title))
                } ?? false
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
    /// contents chapter, retaining an immediately preceding printed caption.
    private static func foldingContentsLists(_ spans: [Span], paragraphs: [PDFParagraph]) -> [Span] {
        func isBareHeading(_ span: Span) -> Bool {
            paragraphs[span.start].printedLink == nil && span.kind != nil && span.partCount == 1 && span.end - span.start == 1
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
            let first = spans[index].start
            let hasCaption = first > 0 && PrintedContents.isCaption(paragraphs[first - 1].text)
            let start = hasCaption ? first - 1 : first
            let stop = spans[end - 1].end
            let list = Span(
                start: start, end: stop, title: hasCaption ? paragraphs[start].text : String(localized: "Contents"),
                level: 0, part: 1, partCount: 1, headingParagraph: hasCaption ? start : nil,
                length: paragraphs[start..<stop].reduce(-1) { $0 + $1.length + 1 },
                isContentsList: true, kind: nil)
            if hasCaption, var front = folded.last, front.end == first {
                folded.removeLast()
                front.end -= 1
                front.length -= paragraphs[start].length + 1
                if front.start < front.end { folded.append(front) }
            }
            folded.append(list)
            index = end
        }
        return folded
    }
}
