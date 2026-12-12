import CoreGraphics
@testable import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// The book's colors under the marks (decision 70, "Adapted to theme"): a color is fitted
/// to the page alone, so a mark never pales it on the rest of the page; where an opaque
/// mark (the sentence read aloud, a search hit, a selection) covers it, the text is drawn
/// again over the mark, the color fitted to the mark. Measured in the pixels drawn, at the
/// screen's 3x, on pages and scrolling slices, on every built-in theme, with Increase
/// Contrast's 7:1.
@Suite struct BookColorsOnMarksTests {
    static let scale: CGFloat = 3

    /// A page or a slice drawn at `scale`, read back pixel by pixel.
    struct Drawn {
        let context: CGContext
        let width: Int
        let height: Int

        init(size: CGSize, background: ReaderColor? = nil, _ draw: (CGContext) -> Void) {
            width = Int((size.width * BookColorsOnMarksTests.scale).rounded(.up))
            height = Int((size.height * BookColorsOnMarksTests.scale).rounded(.up))
            context = Fixture.bitmap(width: width, height: height)
            if let background {
                context.setFillColor(background.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: BookColorsOnMarksTests.scale, y: -BookColorsOnMarksTests.scale)
            draw(context)
        }

        init(_ frame: PageFrame, highlights: [PageHighlight] = []) {
            self.init(size: frame.pageSize) { frame.draw(in: $0, highlights: highlights) }
        }

        func pixel(x: Int, y: Int) -> ReaderColor {
            let data = context.data!.assumingMemoryBound(to: UInt8.self)
            let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return ReaderColor(
                red: Double(data[index]) / 255, green: Double(data[index + 1]) / 255, blue: Double(data[index + 2]) / 255)
        }

        /// The pixels inside `rects` (points), each shrunk by `inset` points so no edge pixel
        /// of a neighbor counts.
        func pixels(in rects: [CGRect], inset: CGFloat = 1) -> [ReaderColor] {
            var found: [ReaderColor] = []
            for rect in rects {
                let inner = rect.insetBy(dx: inset, dy: inset)
                guard !inner.isEmpty else { continue }
                let scale = BookColorsOnMarksTests.scale
                for y in Int((inner.minY * scale).rounded(.up))..<Int((inner.maxY * scale).rounded(.down)) {
                    for x in Int((inner.minX * scale).rounded(.up))..<Int((inner.maxX * scale).rounded(.down)) {
                        found.append(pixel(x: x, y: y))
                    }
                }
            }
            return found
        }

        /// The pixel inside `rects` that stands out most from `ground`: a glyph's ink where it
        /// covers the pixel whole.
        func inkiest(in rects: [CGRect], on ground: ReaderColor) -> ReaderColor? {
            pixels(in: rects).max { ReaderPalette.contrast($0, ground) < ReaderPalette.contrast($1, ground) }
        }
    }

    static func page(_ text: ChapterText, containing offset: Int = 0) async throws -> PageFrame {
        let pages = await PageLayoutEngine().pagination(of: text, in: Fixture.phone).pages
        let page = try #require(pages.first { $0.range.contains(offset) })
        return PageFrame(text: text, page: page, spec: Fixture.phone)
    }

    static func close(_ first: ReaderColor, _ second: ReaderColor, within units: Double = 2) -> Bool {
        abs(first.red - second.red) * 255 <= units && abs(first.green - second.green) * 255 <= units
            && abs(first.blue - second.blue) * 255 <= units
    }

    /// Royal blue with the sentence read aloud over the first half of it: off the mark it is
    /// drawn in its color fitted to the page, as saturated as the page allows (on 深色 far
    /// more than the pale tint the mark asked for); on the mark it is drawn again, fitted to
    /// the mark, at 4.5:1 against it (7:1 under Increase Contrast).
    @Test(arguments: ReaderTheme.named, [false, true])
    func royalBlueKeepsItsColorOffTheMarkAndReadsOnIt(theme: ReaderTheme, increasedContrast: Bool) async throws {
        let marked = MarkedChapter.paragraphs(4)
        let text = Fixture.formatted(marked.content, theme: theme, increasedContrast: increasedContrast)
        let blue = marked.colored[0]
        let frame = try await Self.page(text, containing: blue.lowerBound)
        let palette = theme.palette
        let mark = palette.listeningHighlight
        let half = blue.lowerBound + blue.count / 2
        let drawn = Drawn(frame, highlights: [PageHighlight(range: blue.lowerBound..<half, color: mark.cgColor)])
        let label = "\(theme), Increase Contrast \(increasedContrast)"

        let onPage = palette.fittedBookColor(MarkedChapter.royalBlue, increasedContrast: increasedContrast)
        let off = try #require(drawn.inkiest(in: frame.highlightRects(for: half..<blue.upperBound), on: palette.background))
        #expect(Self.close(off, onPage), "\(label): \(off) for \(onPage)")
        #expect(abs(OKLCH(off).chroma - OKLCH(onPage).chroma) < 0.02, "\(label)")
        if theme == .dark { #expect(OKLCH(off).chroma > 0.1, "\(label): chroma \(OKLCH(off).chroma)") }

        let target = BookColorFitting.contrastTarget(increasedContrast: increasedContrast)
        let onMark = try #require(drawn.inkiest(in: frame.highlightRects(for: blue.lowerBound..<half), on: mark))
        #expect(ReaderPalette.contrast(onMark, mark) >= target, "\(label): \(ReaderPalette.contrast(onMark, mark))")
        let expected = palette.bookColor(MarkedChapter.royalBlue, onMark: mark, increasedContrast: increasedContrast)
        #expect(Self.close(onMark, expected), "\(label): \(onMark) for \(expected)")
    }

    /// Every mark the theme has, over a color of the book, in a scrolling slice as on a
    /// page: the color drawn on it reads against it.
    @Test(arguments: [ReaderTheme.dark, .paper, .black])
    func everyMarkInASliceRedrawsTheColors(theme: ReaderTheme) throws {
        let marked = MarkedChapter.paragraphs(30)
        let text = Fixture.formatted(marked.content, theme: theme)
        let column = ColumnFixture.column(text, around: 0)
        let palette = theme.palette
        let colored = Array(marked.colored.prefix(12))
        var checked = 0
        for range in column.slices(overlapping: column.top..<column.bottom, height: 300) {
            let slice = ColumnSlice(text: text, column: column, slice: range, spec: Fixture.phone)
            for (index, phrase) in colored.enumerated() where !slice.highlightRects(for: phrase).isEmpty {
                let mark = palette.textMarks[index % palette.textMarks.count]
                let drawn = Drawn(size: slice.size) {
                    slice.draw(in: $0, highlights: [PageHighlight(range: phrase, color: mark.cgColor)], pictures: [:])
                }
                let ink = try #require(drawn.inkiest(in: slice.highlightRects(for: phrase), on: mark))
                #expect(ReaderPalette.contrast(ink, mark) >= 4.5, "\(theme) phrase \(index)")
                checked += 1
            }
        }
        #expect(checked >= colored.count)
    }

    /// A colored link's underline under a mark: drawn again with it, in the color the mark
    /// asks, where CoreText draws it.
    @Test(arguments: [ReaderTheme.dark, .paper])
    func anUnderlineUnderAMarkIsDrawnAgainInTheMarksColor(theme: ReaderTheme) async throws {
        let marked = MarkedChapter.paragraphs(4)
        let text = Fixture.formatted(marked.content, theme: theme)
        // The third paragraph's phrase is underlined, in teal.
        let link = marked.colored[2]
        let frame = try await Self.page(text, containing: link.lowerBound)
        let palette = theme.palette
        let mark = palette.listeningHighlight
        let plain = Drawn(frame)
        let drawn = Drawn(frame, highlights: [PageHighlight(range: link, color: mark.cgColor)])
        let rect = try #require(frame.highlightRects(for: link).first)
        let line = try #require(frame.lines.first { $0.range.contains(link.lowerBound) })
        // The rows below the baseline that are ink across the phrase: the underline.
        func underlineRows(_ drawn: Drawn, on ground: ReaderColor) -> [Int] {
            let scale = Self.scale
            let columns = Int((rect.minX + 2) * scale)..<Int((rect.maxX - 2) * scale)
            return (Int((line.baseline + 0.5) * scale)..<Int(rect.maxY * scale)).filter { y in
                let inked = columns.filter { ReaderPalette.contrast(drawn.pixel(x: $0, y: y), ground) > 2 }
                return Double(inked.count) >= Double(columns.count) * 0.8
            }
        }
        let rows = underlineRows(plain, on: palette.background)
        #expect(!rows.isEmpty)
        #expect(underlineRows(drawn, on: mark) == rows)
        let expected = palette.bookColor(ReaderColor(hex: 0x008080), onMark: mark, increasedContrast: false)
        let row = try #require(rows.max { first, second in
            let x = Int(rect.midX * Self.scale)
            return ReaderPalette.contrast(drawn.pixel(x: x, y: first), mark)
                < ReaderPalette.contrast(drawn.pixel(x: x, y: second), mark)
        })
        let underline = drawn.pixel(x: Int(rect.midX * Self.scale), y: row)
        #expect(Self.close(underline, expected, within: 3), "\(underline) for \(expected)")
    }

    /// A struck phrase of spaces (no ink but the line through it) in a color of the book:
    /// under a mark, the line is drawn again in the color fitted to the mark.
    @Test func aStrikethroughUnderAMarkIsDrawnAgainInTheMarksColor() async throws {
        var chapter = FormattedChapter()
        let spaces = String(repeating: "\u{3000}", count: 6)
        chapter.paragraph(
            MarkedChapter.sentences[0], marked: spaces, name: "struck", [.strikethrough, .color(MarkedChapter.royalBlue)],
            after: MarkedChapter.sentences[1])
        let text = Fixture.formatted(chapter.content, theme: .dark)
        let frame = try await Self.page(text)
        let palette = ReaderTheme.dark.palette
        let mark = palette.listeningHighlight
        let struck = chapter.range("struck")
        let drawn = Drawn(frame, highlights: [PageHighlight(range: struck, color: mark.cgColor)])
        let line = try #require(drawn.inkiest(in: frame.highlightRects(for: struck), on: mark))
        let expected = palette.bookColor(MarkedChapter.royalBlue, onMark: mark, increasedContrast: false)
        #expect(ReaderPalette.contrast(line, mark) >= 4.5)
        #expect(Self.close(line, expected, within: 3), "\(line) for \(expected)")
    }

    /// The theme's text needs nothing more on a mark: a mark over it alone is not drawn
    /// again, and with the book's formatting off nothing is. Under a mark that is drawn
    /// again, the theme's text is drawn as before.
    @Test func onlyMarksOverTheBooksColorsAreDrawnAgain() async throws {
        let marked = MarkedChapter.paragraphs(4)
        let palette = ReaderTheme.dark.palette
        let mark = palette.listeningHighlight.cgColor
        let text = Fixture.formatted(marked.content, theme: .dark)
        let frame = try await Self.page(text)
        let plain = marked.plain[1]
        let colored = marked.colored[1]
        func placed(_ ranges: [Range<Int>]) -> [PlacedMark] {
            ranges.map { PlacedMark(highlight: PageHighlight(range: $0, color: mark), rects: frame.highlightRects(for: $0)) }
        }
        #expect(frame.marksToRedraw(placed([plain])).isEmpty)
        #expect(frame.marksToRedraw(placed([plain, colored])) == [1])
        let off = Fixture.formatted(marked.content, shows: false, theme: .dark)
        #expect(off.bookColors.isEmpty)
        #expect(try await Self.page(off).marksToRedraw(placed([colored])).isEmpty)
        // Grays are the theme's text.
        var gray = FormattedChapter()
        let darkGray = ReaderColor(hex: 0x333333)
        gray.paragraph(MarkedChapter.sentences[0], marked: "灰色的字", name: "gray", [.color(darkGray)], after: "。")
        #expect(Fixture.formatted(gray.content, theme: .dark).bookColors.isEmpty)

        // The theme's text under a mark drawn again for the color beside it: as under a mark
        // over it alone.
        let whole = plain.lowerBound..<colored.upperBound
        let again = Drawn(frame, highlights: [PageHighlight(range: whole, color: mark)])
        let alone = Drawn(frame, highlights: [PageHighlight(range: plain, color: mark)])
        let rects = frame.highlightRects(for: plain.lowerBound..<(plain.upperBound - 1))
        let first = again.pixels(in: rects)
        let second = alone.pixels(in: rects)
        #expect(first.count == second.count && first.count > 1000)
        #expect(zip(first, second).filter { !Self.close($0, $1, within: 0) }.isEmpty)
    }

    /// A search hit drawn over the sentence read aloud stays on top of it where the sentence
    /// is drawn again for its colors, though the hit itself covers none.
    @Test func aLaterMarkStaysOverAMarkDrawnAgain() async throws {
        let marked = MarkedChapter.paragraphs(4)
        let palette = ReaderTheme.dark.palette
        let text = Fixture.formatted(marked.content, theme: .dark)
        let frame = try await Self.page(text)
        let plain = marked.plain[1]
        let hit = plain.lowerBound..<(plain.lowerBound + 3)
        let listening = PageHighlight(
            range: plain.lowerBound..<marked.colored[1].upperBound, color: palette.listeningHighlight.cgColor)
        let search = PageHighlight(range: hit, color: palette.searchHighlight.cgColor)
        let drawn = Drawn(frame, highlights: [listening, search])
        let rect = try #require(frame.highlightRects(for: hit).first)
        // Its top left corner, above the glyphs' ink.
        let corner = drawn.pixel(x: Int((rect.minX + 1) * Self.scale), y: Int((rect.minY + 0.5) * Self.scale))
        #expect(Self.close(corner, palette.searchHighlight, within: 1), "\(corner)")
    }

    /// A mark is filled as its whole pixels and the strips around them: what filling its
    /// rects at once draws, edges included, at any scale and offset; lines that touch inside
    /// a row of pixels (Line Spacing 0%), or overlap, included.
    @Test(arguments: [1.0, 2, 3])
    func aMarkIsFilledAsCoreGraphicsFillsIt(scale: Double) {
        let rects = [
            CGRect(x: 20.37, y: 10.6, width: 140.21, height: 23.94), CGRect(x: 20.37, y: 42.55, width: 61.08, height: 23.94),
            CGRect(x: 3.5, y: 70, width: 0.2, height: 0.3), CGRect(x: 90, y: 80, width: 30, height: 10),
            // Touching, then overlapping.
            CGRect(x: 100, y: 50.2, width: 60, height: 12.17), CGRect(x: 95, y: 62.37, width: 50, height: 12.17),
            CGRect(x: 165, y: 20.3, width: 30, height: 10.4), CGRect(x: 162, y: 30.45, width: 33, height: 10.4),
        ]
        let size = CGSize(width: 200, height: 100)
        func drawn(_ fill: (CGContext) -> Void) -> [UInt8] {
            let width = Int(size.width * scale)
            let height = Int(size.height * scale)
            let context = Fixture.bitmap(width: width, height: height)
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0.4, y: CGFloat(height) - 0.7)
            context.scaleBy(x: scale, y: -scale)
            context.setFillColor(CGColor(srgbRed: 0.4, green: 0.34, blue: 0.08, alpha: 1))
            fill(context)
            let data = context.data!.assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: data, count: width * height * 4))
        }
        let whole = drawn { $0.fill(rects) }
        let split = drawn { PlacedMark.fill(rects, in: $0) }
        #expect(whole.count == split.count)
        let differences = zip(whole, split).map { abs(Int($0) - Int($1)) }
        #expect(differences.max() ?? 0 <= 1)
        #expect(whole != drawn { _ in })
    }

    /// Drawing a run's glyphs in a color of its own draws what `CTRunDraw` draws in the run's
    /// color: the same glyphs in the same places, a raised, a lowered and a slanted run among
    /// them.
    @Test func aRunDrawnInAnotherColorIsWhereCoreTextDrawsIt() {
        let red = CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        let body = TextStyle.systemFont(size: 19, language: "zh-Hans")
        let italic = TextStyle.adding(.traitItalic, to: TextStyle.font(.system, size: 19, language: "en"))
        let small = CTFontCreateCopyWithAttributes(body, 13, nil, nil)
        let string = NSMutableAttributedString(
            string: "山坡上的风 Wind x2 y3 很大", attributes: [.font: body, .coreTextForegroundColor: red])
        string.addAttribute(.font, value: italic, range: NSRange(location: 6, length: 4))
        string.addAttributes([.font: small, .coreTextBaselineOffset: 6], range: NSRange(location: 12, length: 1))
        string.addAttributes([.font: small, .coreTextBaselineOffset: -3], range: NSRange(location: 15, length: 1))
        let line = CTLineCreateWithAttributedString(string)
        let origin = CGPoint(x: 7.25, y: 11.5)
        let size = CGSize(width: 260, height: 40)
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let byCoreText = Drawn(size: size, background: ReaderColor(hex: 0xFFFFFF)) { context in
                context.textMatrix = .identity
                context.textPosition = origin
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
            let byFrame = Drawn(size: size, background: ReaderColor(hex: 0xFFFFFF)) { context in
                PageFrame.drawGlyphs(of: run, at: origin, color: red, in: context)
            }
            let all = [CGRect(origin: .zero, size: size)]
            let first = byCoreText.pixels(in: all, inset: 0)
            #expect(first.contains { $0 != ReaderColor(hex: 0xFFFFFF) })
            #expect(first == byFrame.pixels(in: all, inset: 0), "\(CTRunGetStringRange(run))")
        }
    }
}
