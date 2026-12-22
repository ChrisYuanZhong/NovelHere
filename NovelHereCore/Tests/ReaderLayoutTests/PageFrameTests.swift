import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// A page set for showing (PLAN 4.5 "highlight rects from CTLine offsets"; selection by
/// long-press): its lines are the paginator's, its rects lie on the page, a point finds the
/// character under it, and it draws background, highlights, text and pictures.
@Suite struct PageFrameTests {
    /// Chinese with some Latin words and an emoji (a surrogate pair) among it.
    static let mixed: ChapterContent = {
        var paragraphs = Fixture.passages
        paragraphs[2] = "Hello, world! 这是 NovelHere 的测试 😀 段落，含有 English words 和数字 2026。"
        return ChapterContent(title: "故乡", text: (["故乡"] + paragraphs + paragraphs).joined(separator: "\n"),
                              styleRuns: [.init(range: 0..<2, kind: .heading(level: 1))])
    }()

    /// Line widths alike to a hundredth of a point.
    static func sameWidths(_ widths: [CGFloat], _ expected: [CGFloat]) -> Bool {
        widths.count == expected.count && zip(widths, expected).allSatisfy { abs($0 - $1) < 0.01 }
    }

    static func pages(_ text: ChapterText, _ spec: PageSpec = Fixture.phone, around anchor: Int = 0) async -> [Page] {
        await PageLayoutEngine().pagination(of: text, in: spec, around: anchor).pages
    }

    /// Laid out alone, a page breaks its lines where the whole chapter's layout does, at the
    /// same places on the page.
    @Test func aPageAloneHasTheChaptersLines() async {
        let text = Fixture.text(Self.mixed)
        for page in await Self.pages(text, around: text.length / 3) {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            let whole = chapterFrame(text, page: page, spec: Fixture.phone)
            let lines = CTFrameGetLines(whole) as? [CTLine] ?? []
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(whole, CFRange(location: 0, length: 0), &origins)
            let ranges = lines.map { CTLineGetStringRange($0) }.map { $0.location..<($0.location + $0.length) }
            #expect(frame.lines.map(\.range) == ranges, "page \(page.range)")
            #expect(frame.origins == origins, "page \(page.range)")
            // Justified alike: the page's last line too, though the page ends inside a paragraph
            // (`LineJustification` spreads the lines itself, to CoreText's widths).
            let widths = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
            #expect(Self.sameWidths(frame.lines.map(\.rect.width), widths), "page \(page.range)")
        }
    }

    @Test func linesAndHighlightsLieInsideThePage() async {
        let text = Fixture.text(Self.mixed)
        let column = Fixture.phone.textRect.insetBy(dx: -0.5, dy: -0.5)
        for page in await Self.pages(text) {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            for line in frame.lines { #expect(column.contains(line.rect), "line \(line.range)") }
            var offset = page.range.lowerBound
            while offset < page.range.upperBound {
                guard let sentence = text.sentenceRange(containing: offset), sentence.lowerBound >= offset else {
                    offset += 1
                    continue
                }
                let rects = frame.highlightRects(for: sentence)
                let touched = frame.lines.filter { $0.range.overlaps(sentence) && !$0.range.clamped(to: sentence).isEmpty }
                #expect(rects.count == touched.count, "sentence \(sentence)")
                for (rect, line) in zip(rects, touched) {
                    #expect(column.contains(rect), "sentence \(sentence)")
                    #expect(rect.minY == line.rect.minY && rect.height == line.rect.height)
                }
                offset = sentence.upperBound
            }
            #expect(frame.highlightRects(for: (page.range.upperBound + 1)..<(page.range.upperBound + 9)).isEmpty)
        }
    }

    /// The middle of every character's highlight finds that character again.
    @Test func hitTestingRoundTrips() async throws {
        let text = Fixture.text(Self.mixed)
        let all = units(text)
        var checked = 0
        for page in await Self.pages(text).prefix(4) {
            let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
            var offset = page.range.lowerBound
            while offset < page.range.upperBound {
                let width = UTF16.isLeadSurrogate(all[offset]) ? 2 : 1
                defer { offset += width }
                if all[offset] == 0x0A { continue }
                guard let rect = frame.highlightRects(for: offset..<(offset + width)).first else {
                    // Only a space hanging past a line's end has no room on the page.
                    #expect(all[offset] == 0x20, "offset \(offset)")
                    #expect(frame.lines.contains { $0.range.upperBound == offset + 1 }, "offset \(offset)")
                    continue
                }
                #expect(frame.offset(at: CGPoint(x: rect.midX, y: rect.midY)) == offset, "offset \(offset)")
                checked += 1
            }
        }
        #expect(checked > 1_000)
    }

    @Test func pointsBesideALineFindItsEnds() async throws {
        let text = Fixture.text()
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let line = frame.lines[3]
        #expect(frame.offset(at: CGPoint(x: 2, y: line.rect.midY)) == line.range.lowerBound)
        let last = units(text)[line.range.upperBound - 1] == 0x0A ? line.range.upperBound - 2 : line.range.upperBound - 1
        #expect(frame.offset(at: CGPoint(x: frame.pageSize.width - 2, y: line.rect.midY)) == last)
        // Between two lines: the nearer one.
        let next = frame.lines[4]
        #expect(frame.offset(at: CGPoint(x: 100, y: next.rect.minY - 1))
            .map { next.range.contains($0) } == true)
    }

    @Test func nothingIsUnderAPointAboveOrBelowTheText() async throws {
        let text = Fixture.text()
        let pages = await Self.pages(text)
        let short = PageFrame(text: text, page: try #require(pages.last), spec: Fixture.phone)
        #expect(short.offset(at: CGPoint(x: 100, y: short.lines.last!.rect.maxY + 30)) == nil)
        #expect(short.offset(at: CGPoint(x: 100, y: 3)) == nil)
    }

    @Test func drawingPaintsTheThemeTheHighlightsAndTheText() async throws {
        let text = Fixture.text()
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let highlight = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let sentence = try #require(text.sentenceRange(containing: frame.lines[2].range.lowerBound))
        let drawn = DrawnPage(frame, highlights: [PageHighlight(range: sentence, color: highlight)])

        // The paper color #F7F3EA outside the text.
        let corner = drawn.pixel(x: 3, y: 3)
        #expect(corner.red == 0xF7 && corner.green == 0xF3 && corner.blue == 0xEA)
        // Text ink (#1F1F1F) inside the first body line, none beyond the column.
        let body = frame.lines[2].rect
        var ink = 0
        for x in stride(from: Int(body.minX), to: Int(body.maxX), by: 1) {
            let pixel = drawn.pixel(x: x, y: Int(body.midY))
            if pixel.red < 0x60 && pixel.blue < 0x60 { ink += 1 }
        }
        #expect(ink > 20)
        let margin = drawn.pixel(x: Int(Fixture.phone.textRect.maxX) + 8, y: Int(body.midY))
        #expect(margin.red == 0xF7)
        // The highlight behind the sentence.
        let rect = try #require(frame.highlightRects(for: sentence).first)
        var blue = 0
        for x in stride(from: Int(rect.minX) + 1, to: Int(rect.maxX) - 1, by: 1) {
            let pixel = drawn.pixel(x: x, y: Int(rect.minY) + 1)
            if pixel.blue > 200 && pixel.red < 40 { blue += 1 }
        }
        #expect(blue > Int(rect.width) / 2)
    }

    @Test func aThemePictureFillsThePageUpright() async throws {
        let text = Fixture.text()
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        // Wider than the page: cropped at the sides, its halves stay top and bottom.
        let picture = Fixture.image(width: 1000, height: 1000, top: (0, 0, 1), bottom: (1, 1, 0))
        let drawn = DrawnPage(frame, backdrop: PageBackdrop(picture))
        let top = drawn.pixel(x: 2, y: 2)
        let bottom = drawn.pixel(x: 2, y: Int(frame.pageSize.height) - 3)
        #expect(top.blue > 200 && top.red < 40)
        #expect(bottom.red > 200 && bottom.blue < 40)
    }

    /// The bitmap the page view shows has the page's pixels, and the theme's picture fitted
    /// once to the page's size looks as the picture scaled for that page alone does.
    @Test func aPagesBitmapShowsTheFittedPictureAsTheWholeOne() async throws {
        let text = Fixture.text()
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let picture = PageBackdrop(Fixture.image(width: 1000, height: 1000, top: (0, 0, 1), bottom: (1, 1, 0)))
        let fitted = picture.fitted(to: frame.pageSize, scale: 2)
        #expect(!picture.isFitted(to: frame.pageSize, scale: 2))
        #expect(fitted.isFitted(to: frame.pageSize, scale: 2))
        #expect(!fitted.isFitted(to: frame.pageSize, scale: 3))
        #expect(fitted.picture === picture.picture)

        let image = try #require(frame.image(scale: 2, wideColor: true, backdrop: fitted))
        #expect(image.width == Int(frame.pageSize.width) * 2 && image.height == Int(frame.pageSize.height) * 2)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        let once = DrawnPage(image)
        let whole = DrawnPage(try #require(frame.image(scale: 2, wideColor: true, backdrop: picture)))
        // Down the page's edge, through the picture's seam, and across its text.
        for (x, y) in (0..<once.height).map({ (3, $0) }) + (0..<once.width).map({ ($0, 400) }) {
            let one = once.pixel(x: x, y: y)
            let other = whole.pixel(x: x, y: y)
            #expect(abs(one.red - other.red) <= 2 && abs(one.green - other.green) <= 2 && abs(one.blue - other.blue) <= 2)
        }
        #expect(once.pixel(x: 3, y: 3).blue > 200)
        #expect(once.pixel(x: 3, y: once.height - 4).red > 200)
    }

    /// At a scale the picture was not fitted for, the page still shows it.
    @Test func aPictureFittedForAnotherPageStillFillsThisOne() async throws {
        let text = Fixture.text()
        let page = try #require(await Self.pages(text).first)
        let frame = PageFrame(text: text, page: page, spec: Fixture.phone)
        let picture = PageBackdrop(Fixture.image(width: 1000, height: 1000, top: (0, 0, 1), bottom: (1, 1, 0)))
        let turned = picture.fitted(to: Fixture.phoneLandscape.size, scale: 1)
        let drawn = DrawnPage(try #require(frame.image(scale: 1, wideColor: false, backdrop: turned)))
        #expect(drawn.pixel(x: 2, y: 2).blue > 200)
        #expect(drawn.pixel(x: 2, y: drawn.height - 3).red > 200)
    }
}

/// Right-to-left text on a page: the sentence being read, selections and search hits are
/// marked, a point finds the letter under it, and a page cut inside a mixed paragraph keeps
/// its direction.
@Suite struct RightToLeftPageFrameTests {
    static let appearance = ReaderAppearance(indentsFirstLine: false, justifies: true)
    static let words = ["\u{05E9}\u{05DC}\u{05D5}\u{05DD}", "\u{05E2}\u{05D5}\u{05DC}\u{05DD}", "\u{05D8}\u{05D5}\u{05D1}", "\u{05D0}\u{05D1}\u{05D2}"]

    static func hebrew(_ count: Int) -> String {
        (0..<count).map { words[$0 % words.count] }.joined(separator: " ")
    }

    @Test func rangesOnRightToLeftLinesAreMarked() {
        let text = ChapterText(
            content: ChapterContent(title: "", text: Self.hebrew(60)), appearance: Self.appearance,
            palette: Fixture.palette, language: "he")
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        let column = Fixture.phone.textRect.insetBy(dx: -0.5, dy: -0.5)
        for line in frame.lines {
            let rects = frame.highlightRects(for: line.range)
            #expect(rects.count == 1, "line \(line.range)")
            guard let rect = rects.first else { continue }
            #expect(column.contains(rect))
            #expect(rect.width > line.rect.width * 0.9)
            #expect(rect.minY == line.rect.minY && rect.height == line.rect.height)
        }
        // One word: one rect, inside its line's.
        let word = frame.lines[0].range.lowerBound..<(frame.lines[0].range.lowerBound + 4)
        let rects = frame.highlightRects(for: word)
        #expect(rects.count == 1)
        #expect(rects.first.map { $0.width > 5 && $0.maxX <= frame.lines[0].rect.maxX + 0.5 } ?? false)
    }

    @Test func aPointFindsTheRightToLeftLetterUnderIt() throws {
        let text = ChapterText(
            content: ChapterContent(title: "", text: Self.hebrew(12)), appearance: Self.appearance,
            palette: Fixture.palette, language: "he")
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        let line = try #require(frame.lines.first)
        let ctLine = frame.ctLines[0]
        let units = Array(text.text.utf16)
        for offset in line.range where units[offset] != 0x20 && units[offset] != 0x0A {
            let extent = try #require(PageFrame.extents(of: ctLine, from: offset, to: offset + 1, width: line.rect.width).first)
            let x = frame.textRect.minX + frame.origins[0].x + (extent.lowerBound + extent.upperBound) / 2
            #expect(frame.offset(at: CGPoint(x: x, y: line.rect.midY)) == offset, "letter \(offset)")
        }
    }

    /// An English paragraph that quotes Hebrew, cut for a page right after the Hebrew: the
    /// page's lines are set as the whole chapter's are.
    @Test func aPageCutAfterForeignWordsKeepsItsParagraphsDirection() throws {
        let english = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 3)
        let paragraph = english + Self.hebrew(24) + " " + english + english
        let text = ChapterText(
            content: ChapterContent(title: "", text: paragraph), appearance: Self.appearance,
            palette: Fixture.palette, language: "en")
        let whole = chapterFrame(text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        let lines = CTFrameGetLines(whole) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(whole, CFRange(location: 0, length: 0), &origins)
        let ranges = lines.map { CTLineGetStringRange($0) }.map { $0.location..<($0.location + $0.length) }
        let units = Array(text.text.utf16)
        // The first line with 16 units of Hebrew (and spaces) before it.
        let cut = try #require(ranges.indices.dropFirst().first { index in
            let start = ranges[index].lowerBound
            return start >= 16 && units[(start - 16)..<start].allSatisfy { $0 == 0x20 || (0x05D0...0x05EA).contains($0) }
        })
        let frame = PageFrame(text: text, page: Page(range: ranges[cut].lowerBound..<text.length), spec: Fixture.phone)
        #expect(frame.lines.map(\.range) == Array(ranges[cut...]))
        #expect(frame.origins.map(\.x) == origins[cut...].map(\.x))
        #expect(PageFrameTests.sameWidths(
            frame.lines.map(\.rect.width), lines[cut...].map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }))
        // The directions of the line's runs, one for each stretch of them that goes one way
        // (a justified line's spaces are runs of their own).
        let directions = { (line: CTLine) in
            (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).map { CTRunGetStatus($0).contains(.rightToLeft) }
                .reduce(into: [Bool]()) { if $0.last != $1 { $0.append($1) } }
        }
        #expect(frame.ctLines.map(directions) == lines[cut...].map(directions))
    }
}
