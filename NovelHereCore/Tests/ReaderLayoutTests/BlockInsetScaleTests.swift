import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// The book's blocks in a narrow column (decision 70): at a large size, quotations one in
/// another and the first-line indent inside them would take more than the column, so their
/// insets and that indent are scaled down, for the whole chapter, until they take at most
/// half the column; the layout's strings and the blocks' rules and boxes alike, on pages
/// and in scrolling slices. The text is NovelHere's own (`MarkedChapter.sentences`).
@Suite struct BlockInsetScaleTests {
    /// A 247-point column: a small phone's text width at the default margins.
    static let narrow = PageSpec(
        size: CGSize(width: 287, height: 700), insets: PageInsets(top: 50, left: 20, bottom: 40, right: 20))

    /// A paragraph of a few sample sentences.
    static func paragraph(_ index: Int, sentences count: Int = 3) -> String {
        (0..<count).map { MarkedChapter.sentences[(index + $0) % MarkedChapter.sentences.count] }.joined()
    }

    /// Plain paragraphs around three quotations one in another, the deepest holding a
    /// paragraph of its own; with `box`, a box around the whole nest (four deep, as deep as
    /// blocks are drawn).
    static func nested(box: Bool = false) -> FormattedChapter {
        var chapter = FormattedChapter()
        chapter.paragraph(paragraph(0), name: "before")
        chapter.paragraph(paragraph(1), name: "q1")
        chapter.paragraph(paragraph(2), name: "q2")
        chapter.paragraph(paragraph(3, sentences: 5), name: "q3")
        chapter.paragraph(paragraph(4), name: "q1after")
        chapter.paragraph(paragraph(5), name: "after")
        chapter.paragraph(paragraph(6), name: "last")
        chapter.block(.block(.quote, accent: nil), from: "q1", to: "q1after")
        chapter.block(.block(.quote, accent: nil), from: "q2", to: "q3")
        chapter.block(.block(.quote, accent: nil), from: "q3", to: "q3")
        if box { chapter.block(.block(.box, accent: ReaderColor(hex: 0x008080)), from: "q1", to: "q1after") }
        return chapter
    }

    static func pages(_ text: ChapterText, _ spec: PageSpec) async -> [Page] {
        await PageLayoutEngine().pagination(of: text, in: spec).pages
    }

    /// The lines of a frame (page or slice) that show `range`.
    static func lines(_ lines: [PageLine], in range: Range<Int>) -> [PageLine] {
        lines.filter { range.contains($0.range.lowerBound) }
    }

    /// Three quotations one in another at 40 pt in a 247-point column: their insets (60
    /// points each) and the 80-point first-line indent would take 260 points, more than the
    /// column. They take half of it; every line keeps its text inside the column; a
    /// paragraph outside the quotations keeps its whole indent; each rule stays beside its
    /// quotation's text, scaled as the insets are; a box around them is inset on both sides.
    @Test(arguments: [false, true])
    func nestedQuotationsTakeAtMostHalfANarrowColumn(box: Bool) async throws {
        let chapter = Self.nested(box: box)
        let text = Fixture.formatted(chapter.content, size: 40)
        let column = Self.narrow.textRect
        let style = text.style
        let scale = text.blockScale(columnWidth: column.width)
        // A box's inset on each side.
        let boxInset = box ? style.boxInset : 0
        let reach = 3 * style.quoteInset + boxInset + style.firstLineIndent + boxInset
        #expect(abs(scale - column.width / 2 / reach) < 0.001, "\(scale)")
        #expect(scale < 0.5)

        let pages = await Self.pages(text, Self.narrow)
        #expect(pages.first?.range.lowerBound == 0 && pages.last?.range.upperBound == text.length)
        var checked = Set<String>()
        for page in pages {
            let frame = PageFrame(text: text, page: page, spec: Self.narrow)
            #expect(frame.blockScale == scale)
            // The page alone has the chapter's lines, its blocks scaled alike.
            let whole = chapterFrame(text, page: page, spec: Self.narrow)
            let wholeLines = (CTFrameGetLines(whole) as? [CTLine] ?? []).map(CTLineGetStringRange)
            #expect(frame.lines.map(\.range) == wholeLines.map { $0.location..<($0.location + $0.length) })
            for line in frame.lines {
                #expect(line.rect.minX >= column.minX - 0.5 && line.rect.maxX <= column.maxX + 0.5, "\(line.rect)")
                #expect(line.range.count >= 2 || text.text.utf16.count == line.range.upperBound, "\(line.range)")
            }
            // The deepest quotation: its first line at all the insets and the indent, scaled,
            // within half the column; its other lines at the insets alone.
            let deepest = Self.lines(frame.lines, in: chapter.range("q3"))
            if let first = deepest.first, first.range.lowerBound == chapter.range("q3").lowerBound {
                let indent = first.rect.minX - column.minX
                #expect(indent <= column.width / 2 + 0.5, "\(indent)")
                #expect(abs(indent - scale * (3 * style.quoteInset + boxInset + style.firstLineIndent)) < 1, "\(indent)")
                checked.insert("first")
            }
            for line in deepest.dropFirst() {
                #expect(abs(line.rect.minX - column.minX - scale * (3 * style.quoteInset + boxInset)) < 1)
                if box { #expect(line.rect.maxX <= column.maxX - scale * boxInset + 0.5) }
                checked.insert("rest")
            }
            // Outside the blocks, the whole indent.
            if let first = Self.lines(frame.lines, in: chapter.range("after")).first,
                first.range.lowerBound == chapter.range("after").lowerBound
            {
                #expect(abs(first.rect.minX - column.minX - style.firstLineIndent) < 1)
                checked.insert("outside")
            }
            // The rules: each beside its quotation's text, at its scaled place and width.
            let rules = frame.blockShapes(reachingBeyond: false).compactMap { shape -> CGRect? in
                if case .rule = shape.paint { shape.shape } else { nil }
            }
            if !deepest.isEmpty {
                #expect(rules.count == 3)
                for (depth, rule) in rules.enumerated() {
                    let offset = CGFloat(depth) * style.quoteInset + boxInset + style.quoteRuleOffset
                    #expect(abs(rule.minX - column.minX - scale * offset) < 0.01, "\(rule)")
                    #expect(abs(rule.width - scale * style.quoteRuleWidth) < 0.01)
                }
                let textStart = deepest.map(\.rect.minX).min() ?? 0
                #expect(rules.allSatisfy { $0.maxX < textStart }, "\(rules)")
                checked.insert("rules")
            }
            // The box spans the column; its text is inset from both its edges.
            for shape in frame.blockShapes(reachingBeyond: false) {
                guard case .box = shape.paint else { continue }
                #expect(shape.visible.minX == column.minX && shape.visible.maxX == column.maxX)
            }
        }
        #expect(checked == ["first", "rest", "outside", "rules"])
    }

    /// The same chapter scrolled: the slices' lines are the pages' lines, where the pages
    /// have them, and their rules are scaled alike.
    @Test func slicesScaleTheBlocksAsPagesDo() async throws {
        let chapter = Self.nested(box: true)
        let text = Fixture.formatted(chapter.content, size: 40)
        let column = ColumnFixture.column(text, Self.narrow)
        let scale = text.blockScale(columnWidth: Self.narrow.textRect.width)
        #expect(scale < 1)
        var pageLines: [Range<Int>: CGFloat] = [:]
        for page in await Self.pages(text, Self.narrow) {
            for line in PageFrame(text: text, page: page, spec: Self.narrow).lines { pageLines[line.range] = line.rect.minX }
        }
        var checked = 0
        var rulesSeen = 0
        for range in column.slices(overlapping: column.top..<column.bottom, height: 300) {
            let slice = ColumnSlice(text: text, column: column, slice: range, spec: Self.narrow)
            #expect(slice.frame.blockScale == scale)
            for line in slice.lines {
                let minX = try #require(pageLines[line.range], "\(line.range)")
                #expect(abs(line.rect.minX - minX) < 0.01, "\(line.range)")
                checked += 1
            }
            let rules = slice.frame.blockShapes(reachingBeyond: true).compactMap { shape -> CGRect? in
                if case .rule = shape.paint { shape.shape } else { nil }
            }
            for rule in rules {
                #expect(abs(rule.width - scale * text.style.quoteRuleWidth) < 0.01)
                #expect(rule.maxX < Self.narrow.textRect.minX + Self.narrow.textRect.width / 2)
            }
            rulesSeen += rules.count
            _ = DrawnSlice(slice)
        }
        #expect(checked == column.lines.count)
        #expect(rulesSeen >= 3)
    }

    /// The same blocks in a right-to-left book, whose quotations are inset from the right and
    /// whose box is inset from both sides, the left one by the paragraph's tail indent (which
    /// CoreText sets twice too far left in a right-to-left paragraph, out of the box and the
    /// column): every line in the column, the blocks' lines inside the box, the deepest
    /// quotation's lines (but its first) up to all the insets from the right; slices as pages.
    @Test(arguments: [19.0, 40], [false, true])
    func rightToLeftBlocksStayInTheColumnAndTheBox(size: Double, box: Bool) async throws {
        let chapter = Self.nested(box: box)
        let text = ChapterText(
            content: chapter.content, appearance: ReaderAppearance(fontSize: size), palette: Fixture.palette,
            language: "ar")
        #expect(text.style.isRightToLeft)
        let column = Self.narrow.textRect
        let style = text.style
        let scale = text.blockScale(columnWidth: column.width)
        let boxInset = box ? scale * style.boxInset : 0
        let q3 = chapter.range("q3")
        var pageLines: [Range<Int>: CGRect] = [:]
        var inset = 0
        var deepest: [CGFloat] = []
        for page in await Self.pages(text, Self.narrow) {
            let frame = PageFrame(text: text, page: page, spec: Self.narrow)
            for line in frame.lines {
                pageLines[line.range] = line.rect
                #expect(line.rect.minX >= column.minX - 0.5 && line.rect.maxX <= column.maxX + 0.5, "\(line.rect)")
                guard BookFormatting.overlaps(line.range, text.insetParagraphs) else { continue }
                #expect(line.rect.minX >= column.minX + boxInset - 0.5, "\(line.rect)")
                inset += 1
                guard q3.contains(line.range.lowerBound), line.range.lowerBound != q3.lowerBound else { continue }
                deepest.append(column.maxX - line.rect.maxX)
            }
        }
        #expect(inset > 10 && deepest.count > 2)
        let insets = scale * 3 * style.quoteInset + boxInset
        #expect(deepest.allSatisfy { $0 >= insets - 0.5 }, "\(deepest) for \(insets)")
        #expect(deepest.contains { abs($0 - insets) < 1 }, "\(deepest) for \(insets)")
        let columnLayout = ColumnFixture.column(text, Self.narrow)
        for range in columnLayout.slices(overlapping: columnLayout.top..<columnLayout.bottom, height: 300) {
            let slice = ColumnSlice(text: text, column: columnLayout, slice: range, spec: Self.narrow)
            for line in slice.lines {
                let rect = try #require(pageLines[line.range], "\(line.range)")
                #expect(abs(line.rect.minX - rect.minX) < 0.01 && abs(line.rect.width - rect.width) < 0.01)
            }
        }
    }

    /// At the reader's usual sizes nothing is scaled: the strings are the chapter's own.
    @Test func atUsualSizesTheBlocksKeepTheirInsets() {
        let chapter = Self.nested(box: true)
        for size in [12.0, 19] {
            let text = Fixture.formatted(chapter.content, size: size)
            #expect(text.blockScale(columnWidth: Fixture.phone.textRect.width) == 1, "\(size)")
            #expect(LayoutString(text: text, column: Fixture.phone.textRect.size).string === text.string)
        }
        // Without blocks there is nothing to scale, however narrow the column.
        let plain = Fixture.formatted(Fixture.chapter(), size: 40)
        #expect(plain.blockScale(columnWidth: 100) == 1)
    }

    /// Extremes: the largest size in a column far narrower than a phone's, blocks nested
    /// deeper than drawn, pages and slices: every line in the column, the blocks' lines
    /// within half of it, and the whole chapter laid out.
    @Test func theLargestSizeInATinyColumn() async throws {
        var chapter = Self.nested(box: true)
        chapter.block(.block(.box, accent: nil), from: "q2", to: "q3")
        let spec = PageSpec(size: CGSize(width: 160, height: 400), insets: PageInsets(top: 20, left: 8, bottom: 20, right: 8))
        let text = Fixture.formatted(chapter.content, size: 40)
        let scale = text.blockScale(columnWidth: spec.textRect.width)
        #expect(scale > 0 && scale < 0.3)
        let pages = await Self.pages(text, spec)
        #expect(pages.last?.range.upperBound == text.length)
        for page in pages {
            let frame = PageFrame(text: text, page: page, spec: spec)
            for line in frame.lines {
                #expect(line.rect.minX >= spec.textRect.minX - 0.5 && line.rect.maxX <= spec.textRect.maxX + 0.5)
                if BookFormatting.overlaps(line.range, text.insetParagraphs) {
                    #expect(line.rect.minX - spec.textRect.minX <= spec.textRect.width / 2 + 0.5)
                }
            }
            _ = DrawnPage(frame)
        }
        let column = ColumnFixture.column(text, spec)
        #expect(column.lines.last?.range.upperBound == text.length)
        for range in column.slices(overlapping: column.top..<column.bottom, height: 200) {
            _ = DrawnSlice(ColumnSlice(text: text, column: column, slice: range, spec: spec))
        }
    }
}
