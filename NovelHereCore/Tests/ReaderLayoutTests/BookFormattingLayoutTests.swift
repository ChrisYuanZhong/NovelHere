import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// The book's own formatting laid out and drawn (decision 70): pages stay the paginator's
/// and deterministic, hit testing and marks still find the characters, the set-off blocks
/// are drawn behind the marks and the text on pages and in slices alike, strikethroughs
/// through the glyphs, and no run, however odd, stops a chapter from being set and drawn.
@Suite struct BookFormattingLayoutTests {
    /// 故乡 with every kind of the book's formatting, three times over, so the blocks fall
    /// across pages and slices.
    static let content: ChapterContent = {
        let one = FormattedChapter.everything.content
        let text = Array(repeating: one.text, count: 3).joined(separator: "\n")
        let length = one.text.utf16.count + 1
        let runs = (0..<3).flatMap { copy in
            one.styleRuns.map { run in
                let shift = copy * length
                return ChapterContent.StyleRun(
                    range: (run.range.lowerBound + shift)..<(run.range.upperBound + shift), kind: run.kind)
            }
        }
        return ChapterContent(title: "故乡", text: text, styleRuns: ChapterContent.StyleRun.stored(runs, in: text))
    }()

    static func pages(_ text: ChapterText, _ spec: PageSpec = Fixture.phone, around anchor: Int = 0) async -> [Page] {
        await PageLayoutEngine().pagination(of: text, in: spec, around: anchor).pages
    }

    @Test func paginationIsDeterministicAndTheFormattingMovesTheBreaks() async {
        let text = Fixture.formatted(Self.content)
        let first = await Self.pages(text)
        let again = await Self.pages(Fixture.formatted(Self.content))
        #expect(first.map(\.range) == again.map(\.range))
        // From another anchor, the pages from the anchor's page on are the same.
        let fromMiddle = await Self.pages(text, around: first[first.count / 2].range.lowerBound)
        #expect(fromMiddle.map(\.range).suffix(first.count / 2) == first.map(\.range).suffix(first.count / 2))
        let off = await Self.pages(Fixture.formatted(Self.content, shows: false))
        #expect(off.map(\.range) != first.map(\.range))
        // Another theme lays out alike.
        #expect(await Self.pages(Fixture.formatted(Self.content, theme: .black)).map(\.range) == first.map(\.range))
    }

    /// Laid out alone, a page of formatted text breaks its lines where the whole chapter's
    /// layout does, at the same places.
    @Test func aFormattedPageAloneHasTheChaptersLines() async {
        let text = Fixture.formatted(Self.content)
        for page in await Self.pages(text) {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            let whole = chapterFrame(text, page: page, spec: Fixture.phone)
            let lines = CTFrameGetLines(whole) as? [CTLine] ?? []
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(whole, CFRange(location: 0, length: 0), &origins)
            let ranges = lines.map { CTLineGetStringRange($0) }.map { $0.location..<($0.location + $0.length) }
            #expect(frame.lines.map(\.range) == ranges, "page \(page.range)")
            #expect(frame.origins == origins, "page \(page.range)")
        }
    }

    /// The middle of every character's highlight finds that character again, inset,
    /// centered, enlarged and raised characters included.
    @Test func hitTestingRoundTripsThroughFormattedText() async {
        let text = Fixture.formatted(Self.content)
        let all = units(text)
        var checked = 0
        for page in await Self.pages(text).prefix(4) {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            for offset in page.range where all[offset] != 0x0A && !UTF16.isTrailSurrogate(all[offset]) {
                guard let rect = frame.highlightRects(for: offset..<(offset + 1)).first else {
                    #expect(all[offset] == 0x20, "offset \(offset)")
                    continue
                }
                #expect(Fixture.phone.textRect.insetBy(dx: -1, dy: -1).contains(rect), "offset \(offset)")
                #expect(frame.offset(at: CGPoint(x: rect.midX, y: rect.midY)) == offset, "offset \(offset)")
                checked += 1
            }
        }
        #expect(checked > 500)
    }

    /// A quotation's rule beside its text, a box's tint behind its text, both under the
    /// sentence's mark; a strikethrough through its glyphs.
    @Test func aPageDrawsItsBlocksUnderTheMarks() async throws {
        let chapter = FormattedChapter.everything
        let text = Fixture.formatted(Self.content)
        let palette = Fixture.palette
        let quote = chapter.range("quote1")
        let page = try #require(await Self.pages(text).first { $0.range.contains(quote.lowerBound) })
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let shapes = frame.blockShapes(reachingBeyond: false)
        #expect(!shapes.isEmpty)
        let drawn = DrawnPage(frame)

        // The rule, in the text color at 30 % over the page, left of the inset text.
        let rule = try #require(shapes.first { if case .rule = $0.paint { true } else { false } })
        let expected = palette.background.mixed(with: palette.text, share: ReaderPalette.bookRuleShare)
        let ruleLine = try #require(frame.lines.first { $0.range.contains(quote.lowerBound) })
        let rulePixel = drawn.pixel(x: Int(rule.shape.midX), y: Int(ruleLine.rect.midY))
        #expect(abs(rulePixel.red - Int(expected.red * 255)) <= 2 && abs(rulePixel.blue - Int(expected.blue * 255)) <= 2)
        #expect(rule.shape.maxX < ruleLine.rect.minX)
        #expect(rule.shape.minX >= Fixture.phone.textRect.minX)

        // A box drawn behind its text: the tint between its edge and its text.
        if let box = shapes.first(where: { if case .box = $0.paint { true } else { false } }) {
            let tinted = drawn.pixel(x: Int(box.visible.minX) + 4, y: Int(box.visible.midY))
            let page = drawn.pixel(x: 4, y: Int(box.visible.midY))
            #expect(tinted != page)
        }

        // The sentence's mark over the rule's line covers the inset text, not the rule.
        let sentence = try #require(text.sentenceRange(containing: quote.lowerBound + 2))
        let yellow = CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
        let marked = DrawnPage(frame, highlights: [PageHighlight(range: sentence, color: yellow)])
        let rect = try #require(frame.highlightRects(for: sentence).first)
        let markPixel = marked.pixel(x: Int(rect.minX) + 1, y: Int(rect.minY) + 1)
        #expect(markPixel.red == 255 && markPixel.green == 255 && markPixel.blue == 0)
    }

    /// A box's tint is drawn first: a mark in the box is its own color, not tinted, and the
    /// text over it is drawn over both.
    @Test func aBoxIsDrawnUnderTheMarksAndTheText() async throws {
        let chapter = FormattedChapter.everything
        let text = Fixture.formatted(Self.content, theme: .dark)
        let box = chapter.range("box1")
        let page = try #require(await Self.pages(text).first { $0.range.contains(box.lowerBound + 2) })
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let sentence = try #require(text.sentenceRange(containing: box.lowerBound + 2))
        let yellow = CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
        let marked = DrawnPage(frame, highlights: [PageHighlight(range: sentence, color: yellow)])
        let rects = frame.highlightRects(for: sentence)
        #expect(!rects.isEmpty)
        for rect in rects {
            // Its top left corner, above the glyphs' ink.
            let pixel = marked.pixel(x: Int(rect.minX) + 1, y: Int(rect.minY) + 1)
            #expect(pixel.red == 255 && pixel.green == 255 && pixel.blue == 0, "\(rect)")
            // Its lightest pixel is the theme's text, as light as the text is drawn anywhere.
            var lightest = 0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let pixel = marked.pixel(x: x, y: y)
                    if pixel.blue < 0x80 || pixel.red < 0x80 { continue }
                    lightest = max(lightest, pixel.blue)
                }
            }
            #expect(lightest == Int((ReaderTheme.dark.palette.text.blue * 255).rounded()), "\(rect)")
        }
    }

    /// Boxes one in another are drawn as the colors in them are fitted (`bookBoxTint(depth:)`):
    /// their tints laid over each other.
    @Test(arguments: [ReaderTheme.paper, .dark])
    func nestedBoxesShowTheirStackedTint(theme: ReaderTheme) async throws {
        var chapter = FormattedChapter()
        chapter.paragraph(Fixture.passages[0], name: "outer")
        chapter.paragraph(Fixture.passages[1], name: "inner")
        chapter.paragraph(Fixture.passages[2], name: "after")
        chapter.block(.block(.box, accent: nil), from: "outer", to: "after")
        chapter.block(.block(.box, accent: nil), from: "inner", to: "inner")
        let text = Fixture.formatted(chapter.content, theme: theme)
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let drawn = DrawnPage(frame)
        let line = try #require(frame.lines.first { $0.range.contains(chapter.range("inner").lowerBound + 40) })
        let palette = theme.palette
        // Left of the inner box's text: inside both boxes; left of the inner box: the outer
        // one alone.
        let textRect = Fixture.phone.textRect
        for (x, depth) in [(textRect.minX + text.style.boxInset + 4, 2), (textRect.minX + 4, 1)] {
            let pixel = drawn.pixel(x: Int(x), y: Int(line.rect.midY))
            let expected = palette.bookBoxTint(depth: depth)
            #expect(abs(pixel.red - Int((expected.red * 255).rounded())) <= 1, "depth \(depth)")
            #expect(abs(pixel.green - Int((expected.green * 255).rounded())) <= 1, "depth \(depth)")
            #expect(abs(pixel.blue - Int((expected.blue * 255).rounded())) <= 1, "depth \(depth)")
        }
    }

    /// A quotation's rule is beside its text in either direction, whatever the paragraph's
    /// first letter: Hebrew quoted in an English book, English in a Hebrew book.
    @Test func aQuotationsRuleIsBesideItsTextInEitherDirection() async throws {
        let hebrew = Array(repeating: "זהו משפט לדוגמה בעברית.", count: 12).joined(separator: " ")
        for (language, quoted) in [("en", hebrew), ("he", "NovelHere " + hebrew)] {
            var chapter = FormattedChapter()
            chapter.paragraph(quoted, name: "quote", .block(.quote, accent: nil))
            let text = ChapterText(
                content: chapter.content, appearance: ReaderAppearance(), palette: Fixture.palette, language: language)
            let page = try #require(await Self.pages(text).first)
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            let rule = try #require(frame.blockShapes(reachingBeyond: false).first).shape
            let lines = frame.lines.filter { $0.range.overlaps(chapter.range("quote")) }
            #expect(lines.count > 2)
            for line in lines {
                if language == "he" {
                    #expect(rule.minX > line.rect.maxX, "\(language): \(line.rect)")
                    #expect(line.rect.maxX <= Fixture.phone.textRect.maxX - text.style.quoteInset + 0.5)
                } else {
                    #expect(rule.maxX < line.rect.minX, "\(language): \(line.rect)")
                    #expect(line.rect.minX >= Fixture.phone.textRect.minX + text.style.quoteInset - 0.5)
                }
            }
        }
    }

    @Test func aBoxSpansItsLinesWithPaddingAndRoundsOnlyWhereItBeginsAndEnds() async throws {
        let chapter = FormattedChapter.everything
        let text = Fixture.formatted(Self.content)
        let box = chapter.range("box1")
        let pages = await Self.pages(text)
        let page = try #require(pages.first { $0.range.contains(box.lowerBound) })
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let shape = try #require(frame.blockShapes(reachingBeyond: false).first { if case .box = $0.paint { true } else { false } })
        let first = try #require(frame.lines.first { $0.range.contains(box.lowerBound) })
        #expect(shape.visible.minY == first.rect.minY - text.style.boxPadding)
        #expect(shape.visible.minX == Fixture.phone.textRect.minX)
        #expect(shape.visible.maxX == Fixture.phone.textRect.maxX)
        // Its text is inset inside it.
        #expect(first.rect.minX >= shape.visible.minX + text.style.boxInset)
        #expect(shape.cornerRadius > 0)
        // It begins on this page: its top is its own.
        #expect(shape.shape.minY == shape.visible.minY)
    }

    /// A box cut by the slices' seams is drawn whole: every row of the band it covers is
    /// tinted in one slice or the other.
    @Test func slicesDrawABlockWithoutASeam() throws {
        let text = Fixture.formatted(Self.content)
        let column = ColumnFixture.column(text, around: 0)
        let height: CGFloat = 60
        let slices = column.slices(overlapping: (column.top - 100)..<(column.bottom + 100), height: height)
        let chapter = FormattedChapter.everything
        let boxText = chapter.range("box1")
        let firstLine = try #require(column.lines.first { $0.range.contains(boxText.lowerBound) })
        let boxEnd = text.paragraphRange(containing: chapter.range("boxRed").lowerBound).upperBound
        let lastLine = try #require(column.lines.last { $0.range.lowerBound < boxEnd })
        // Rows from the box's first line's top to its last line's bottom, column coordinates.
        let rows = Int(firstLine.top.rounded(.up))..<Int(lastLine.bottom.rounded(.down))
        var tinted = Set<Int>()
        let x = Int(Fixture.phone.textRect.minX) + 3
        for range in slices where range.band.overlaps(CGFloat(rows.lowerBound)..<CGFloat(rows.upperBound)) {
            let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
            let drawn = DrawnSlice(slice)
            for y in 0..<drawn.height where drawn.pixel(x: x, y: y).alpha > 0 {
                tinted.insert(Int(range.band.lowerBound) + y)
            }
        }
        let missing = rows.filter { !tinted.contains($0) }
        #expect(missing.isEmpty, "untinted rows \(missing)")
        #expect(slices.count > 3)
    }

    /// A box that opens or closes the chapter is drawn whole in its scrolling slices: its
    /// padding, frame and corners there are not cut off at the chapter's first or last
    /// slice's edge.
    @Test(arguments: [0.45, 0])
    func aBoxAtTheChaptersEndsIsDrawnWholeInItsSlices(lineSpacing: Double) throws {
        var chapter = FormattedChapter()
        let teal = ReaderColor(hex: 0x008080)
        chapter.paragraph(Fixture.passages[0], name: "first", .block(.box, accent: teal))
        for index in 1..<6 { chapter.paragraph(Fixture.passages[index]) }
        chapter.paragraph(Fixture.passages[6], name: "last", .block(.box, accent: teal))
        let text = ChapterText(
            content: chapter.content, appearance: ReaderAppearance(lineSpacing: lineSpacing, showsBookFormatting: true),
            palette: Fixture.palette)
        let column = ColumnFixture.column(text, around: 0)
        let slices = column.slices(overlapping: (column.top - 100)..<(column.bottom + 100), height: 60)
        let padding = text.style.boxPadding
        let frame = Fixture.palette.bookRuleColor(accent: teal, increasedContrast: false)
        let x = Int(Fixture.phone.textRect.midX)
        let first = try #require(slices.first)
        let last = try #require(slices.last)
        // The bands reach the boxes' outer edges.
        #expect(first.band.lowerBound <= column.top - padding)
        #expect(last.band.upperBound >= column.bottom + padding)
        for (range, edge, inward) in [(first, column.top - padding, 1.0), (last, column.bottom + padding, -1.0)] {
            let drawn = DrawnSlice(ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone))
            let edgeRow = edge - range.band.lowerBound
            // Between the line and the edge, the box's tint (no glyph reaches there).
            let line = inward > 0 ? column.top - range.band.lowerBound : column.bottom - range.band.lowerBound
            let padRows = Int(min(edgeRow, line).rounded(.up))..<Int(max(edgeRow, line).rounded(.down))
            for row in padRows where row >= 0 && row < drawn.height {
                #expect(drawn.pixel(x: x, y: row).alpha > 0, "row \(row)")
            }
            // The frame's 1-point edge, drawn across one or two rows there (antialiased at
            // a fractional edge): about a row's worth of it over the tint, in its color.
            let tint = Double(Fixture.palette.bookBoxFill.opacity) * 255
            let rows = (Int(edgeRow.rounded(.down)) - 2)...(Int(edgeRow.rounded(.up)) + 1)
            let framed = rows.filter { $0 >= 0 && $0 < drawn.height }.map { drawn.pixel(x: x, y: $0) }
            let coverage = framed.map { max(Double($0.alpha) - tint, 0) / (255 - tint) }.reduce(0, +)
            #expect(coverage > 0.6, "\(framed)")
            let most = try #require(framed.max { $0.alpha < $1.alpha })
            #expect(abs(Double(most.green) / Double(max(most.alpha, 1)) - frame.green) < 0.1, "\(most)")
        }
    }

    @Test func aStrikethroughIsDrawnThroughItsGlyphs() async throws {
        var chapter = FormattedChapter()
        // Ideographic spaces have no ink: only the line through them is drawn.
        let spaces = String(repeating: "\u{3000}", count: 4)
        chapter.paragraph("前面", marked: spaces, name: "struck", .strikethrough, after: "后面的字")
        chapter.paragraph("前面", marked: spaces, name: "plain", after: "后面的字")
        let text = Fixture.formatted(chapter.content)
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let drawn = DrawnPage(frame)
        func inkRows(_ name: String) throws -> Int {
            let rect = try #require(frame.highlightRects(for: chapter.range(name)).first)
            var rows = 0
            for y in Int(rect.minY)..<Int(rect.maxY) where drawn.pixel(x: Int(rect.midX), y: y).red < 0x80 { rows += 1 }
            return rows
        }
        #expect(try inkRows("struck") >= 1)
        #expect(try inkRows("plain") == 0)
    }

    /// Drawing a page and a slice of everything into a bitmap, every theme, with marks.
    @Test(arguments: ReaderTheme.named)
    func drawingFormattedTextIsSafe(theme: ReaderTheme) async {
        let text = Fixture.formatted(Self.content, theme: theme, increasedContrast: theme == .black)
        let pages = await Self.pages(text)
        for page in pages {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            let sentence = text.sentenceRange(containing: page.range.lowerBound) ?? 0..<0
            _ = DrawnPage(frame, highlights: [PageHighlight(range: sentence, color: theme.palette.listeningHighlight.cgColor)])
        }
        let column = ColumnFixture.column(text, around: text.length / 2)
        for range in column.slices(overlapping: column.top..<column.bottom, height: 300) {
            _ = DrawnSlice(ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone))
        }
    }

    /// Runs as odd as a damaged book's: out of range, empty, overlapping, nested deep,
    /// every kind on every place. Setting, paginating and drawing always end.
    @Test func randomRunsNeverStopAChapter() async {
        var generator = SeededRandom(seed: 70)
        let base = Fixture.chapter()
        let length = base.text.utf16.count
        let kinds: [ChapterContent.StyleRun.Kind] = [
            .heading(level: 2), .emphasis, .strong, .bold, .italic, .color(ReaderColor(hex: 0x4169E1)), .textScale(1.4),
            .textScale(0.5),
            .textScale(.nan), .underline, .strikethrough, .superscript, .subscript, .alignment(.center),
            .alignment(.trailing), .noIndent, .block(.quote, accent: nil), .block(.box, accent: ReaderColor(hex: 0x8B2B22)),
        ]
        for round in 0..<6 {
            var runs: [ChapterContent.StyleRun] = []
            for _ in 0..<300 {
                let lower = Int.random(in: -20...(length + 20), using: &generator)
                let upper = lower + Int.random(in: -5...(length / 3), using: &generator)
                let kind = kinds.randomElement(using: &generator)!
                runs.append(ChapterContent.StyleRun(range: lower..<max(lower, upper), kind: kind))
            }
            // Blocks nested far deeper than drawn.
            for depth in 0..<12 {
                runs.append(ChapterContent.StyleRun(range: depth..<(length - depth), kind: .block(.box, accent: nil)))
            }
            var content = base
            content.styleRuns = runs
            let text = Fixture.formatted(content, theme: round % 2 == 0 ? .paper : .dark)
            #expect(text.blocks.count <= runs.count)
            let pages = await Self.pages(text, Fixture.phoneLandscape)
            #expect(pages.last?.range.upperBound == length)
            for page in pages.prefix(3) {
                _ = DrawnPage(PageFrame(text: text, page: page, spec: Fixture.phoneLandscape))
            }
        }
    }
}

/// SplitMix64: random runs that repeat from run to run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
