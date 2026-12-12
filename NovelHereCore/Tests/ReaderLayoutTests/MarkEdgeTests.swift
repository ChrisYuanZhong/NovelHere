import CoreGraphics
@testable import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// Where a mark's edges and a run's lines meet the pixels: a mark over lines that touch
/// (Line Spacing 0%) is filled as CoreGraphics fills its rects at once, with no seam between
/// the lines; a run's underline drawn again in another color is where CoreText draws it,
/// raised with a superscript, and a run's underline and strikethrough are where a line of
/// two directions puts the run. The text is NovelHere's own.
@Suite struct MarkEdgeTests {
    /// The bytes of a `size` (points) bitmap at `scale`, a dark page with `paint` drawn on it
    /// in page coordinates (y downward) from `origin` (whole points) on, shifted by part of a
    /// pixel as a view may be.
    static func painted(
        size: CGSize, scale: CGFloat, from origin: CGPoint = .zero, _ paint: (CGContext) -> Void
    ) -> [UInt8] {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        let context = Fixture.bitmap(width: width, height: height)
        context.setFillColor(ReaderTheme.dark.palette.background.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0.3, y: CGFloat(height) - 0.2)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -origin.x, y: -origin.y)
        context.setFillColor(ReaderTheme.dark.palette.listeningHighlight.cgColor)
        paint(context)
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: data, count: width * height * 4))
    }

    /// The largest difference in any channel between two drawings of the same size.
    static func largestDifference(_ first: [UInt8], _ second: [UInt8]) -> Int {
        zip(first, second).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    /// The sentence read aloud over lines that touch (Line Spacing 0%, which the reader
    /// offers), in the system font at sizes whose lines end inside a row of pixels: the row
    /// two lines share is filled as filling the rects at once fills it, not left with a
    /// line of the page showing through.
    @Test(arguments: [2.0, 3])
    func aMarkOverLinesThatTouchHasNoSeam(scale: Double) async throws {
        let paragraphs = (0..<4).map { BlockInsetScaleTests.paragraph($0, sentences: 6) }
        let content = ChapterContent(title: "雾", text: paragraphs.joined(separator: "\n"), styleRuns: [])
        var shared = 0
        for size in [20.0, 30, 35] {
            let text = Fixture.text(content, appearance: ReaderAppearance(fontSize: size, lineSpacing: 0))
            let pages = await PageLayoutEngine().pagination(of: text, in: Fixture.phone).pages
            let frame = PageFrame(text: text, page: try #require(pages.first), spec: Fixture.phone)
            let lines = frame.lines
            try #require(lines.count >= 8)
            let range = (lines[1].range.lowerBound + 2)..<(lines[7].range.lowerBound + 3)
            let rects = frame.highlightRects(for: range)
            // Lines that touch, inside a row of pixels.
            shared += zip(rects, rects.dropFirst()).filter { above, below in
                let boundary = below.minY * scale + 0.2
                return abs(above.maxY - below.minY) < 0.01 && abs(boundary - boundary.rounded()) > 0.05
            }.count
            // The rects and a few points around them.
            let bounds = rects.reduce(CGRect.null) { $0.union($1) }
            let origin = CGPoint(x: bounds.minX.rounded(.down) - 2, y: bounds.minY.rounded(.down) - 2)
            let area = CGSize(width: bounds.width + 6, height: bounds.height + 6)
            let whole = Self.painted(size: area, scale: scale, from: origin) { $0.fill(rects) }
            let split = Self.painted(size: area, scale: scale, from: origin) { PlacedMark.fill(rects, in: $0) }
            #expect(Self.largestDifference(whole, split) <= 1, "\(size) pt at \(scale)x")
        }
        #expect(shared > 0)
    }

    /// A line of `string` (attributes over its UTF-16 ranges) in the system font at `size`,
    /// every character underlined in its own color.
    static func underlinedLine(
        _ string: String, size: CGFloat, rightToLeft: Bool = false, colors: [(NSRange, CGColor)],
        raised: NSRange? = nil
    ) -> CTLine {
        let body = TextStyle.systemFont(size: size, language: "en")
        let paragraph = PlatformMutableParagraphStyle()
        paragraph.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        let text = NSMutableAttributedString(
            string: string,
            attributes: [
                .font: body, .coreTextForegroundColor: CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1),
                .coreTextUnderlineStyle: NSNumber(value: CTUnderlineStyle.single.rawValue), .paragraphStyle: paragraph,
            ])
        for (range, color) in colors { text.addAttribute(.coreTextForegroundColor, value: color, range: range) }
        if let raised {
            // As `BookFormatting` sets a superscript.
            let small = CTFontCreateCopyWithAttributes(body, size * BookFormatting.scriptScale, nil, nil)
            let offset = CTFontGetAscent(body) * (1 - BookFormatting.scriptScale)
            text.addAttributes([.font: small, .coreTextBaselineOffset: offset], range: raised)
        }
        return CTLineCreateWithAttributedString(text)
    }

    /// The runs of `line` whose text is in `range`.
    static func runs(of line: CTLine, in range: NSRange) -> [CTRun] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).filter { run in
            let own = CTRunGetStringRange(run)
            return own.location >= range.location && own.location + own.length <= range.location + range.length
        }
    }

    static let blue = CGColor(srgbRed: 0.25, green: 0.41, blue: 0.88, alpha: 1)
    static let red = CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)

    /// The underlines of a line whose runs in `range` are blue, drawn with those runs' in
    /// red (`PageFrame.drawUnderlines`), against CoreText's underlines of the same line with
    /// those runs red: the largest difference in a channel, and how many pixels CoreText
    /// inks. The pixels about a point either side of the runs' ends are left out: there
    /// CoreText's underline segments meet, each antialiased on its own, and one runs a hair
    /// past its glyphs.
    static func recoloredUnderlines(
        _ string: String, size: CGFloat, rightToLeft: Bool = false, range: NSRange, raised: NSRange? = nil,
        others: [(NSRange, CGColor)] = []
    ) -> (difference: Int, inked: Int) {
        func underlined(_ color: CGColor) -> CTLine {
            underlinedLine(string, size: size, rightToLeft: rightToLeft, colors: others + [(range, color)], raised: raised)
        }
        let line = underlined(blue)
        let red = underlined(Self.red)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let scale: CGFloat = 2
        let canvas = CGSize(width: width + 20, height: size * 3)
        let origin = CGPoint(x: 10.25, y: size * 1.5 + 0.35)
        // y upward, as the column's coordinates are.
        func underlines(_ draw: (CGContext) -> Void) -> [UInt8] {
            painted(size: canvas, scale: scale) { context in
                context.translateBy(x: 0, y: canvas.height)
                context.scaleBy(x: 1, y: -1)
                draw(context)
            }
        }
        let byCoreText = underlines { PageFrame.drawUnderlines(of: red, at: origin, recolored: [], in: $0) }
        let runs = runs(of: line, in: range)
        let byFrame = underlines { context in
            PageFrame.drawUnderlines(of: line, at: origin, recolored: runs.map { (run: $0, color: Self.red) }, in: context)
        }
        let page = underlines { _ in }
        // The runs' ends in device pixels (as `painted` shifts them): the leftmost glyph's
        // position, and the runs' width on from it.
        let ends = runs.flatMap { run -> [CGFloat] in
            let count = CTRunGetGlyphCount(run)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            let left = positions.map(\.x).min() ?? 0
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            return [left, left + width].map { 0.3 + scale * (origin.x + $0) }
        }
        let columns = Int((canvas.width * scale).rounded(.up))
        let compared = stride(from: 0, to: page.count, by: 4).filter { index in
            let x = CGFloat(index / 4 % columns) + 0.5
            return ends.allSatisfy { abs(x - $0) > 1.25 * scale }
        }
        let difference = compared.map { index in
            (0..<3).map { abs(Int(byCoreText[index + $0]) - Int(byFrame[index + $0])) }.max() ?? 0
        }.max() ?? 0
        let inked = compared.filter { byCoreText[$0] != page[$0] }.count
        return (difference, inked)
    }

    /// A note's reference, raised and underlined as a link to it is, in a color of the book:
    /// its underline, which CoreText raises with it across the baseline, is drawn again whole
    /// in the mark's color.
    @Test(arguments: [19.0, 40])
    func aRaisedRunsUnderlineIsRecoloredWhole(size: Double) {
        let string = "See note 12 below"
        let note = NSRange(location: 9, length: 2)
        let drawn = Self.recoloredUnderlines(string, size: size, range: note, raised: note)
        #expect(drawn.inked > 50)
        #expect(drawn.difference <= 3, "\(drawn)")
    }

    /// A run of the other direction in a line (an Arabic word in an English line, an
    /// English word in an Arabic one): its underline is drawn again in the new color where
    /// the run is, and its neighbors' stay theirs.
    @Test(arguments: [false, true])
    func aRunOfTheOtherDirectionIsRecoloredWhereItIs(rightToLeft: Bool) {
        let string = rightToLeft ? "مرحبا abc عالم" : "abc مرحبا def"
        let word = rightToLeft ? NSRange(location: 6, length: 3) : NSRange(location: 4, length: 5)
        // The word before it in green, so painting over it shows.
        let before = rightToLeft ? NSRange(location: 0, length: 5) : NSRange(location: 0, length: 3)
        let green = CGColor(srgbRed: 0.1, green: 0.7, blue: 0.2, alpha: 1)
        let drawn = Self.recoloredUnderlines(
            string, size: 19, rightToLeft: rightToLeft, range: word, others: [(before, green)])
        #expect(drawn.inked > 50)
        #expect(drawn.difference <= 3, "\(drawn)")
    }

    /// A struck Arabic word in an English paragraph: the line through it spans the word,
    /// where CoreText set it.
    @Test func aStruckRunOfTheOtherDirectionIsStruckWhereItIs() async throws {
        var chapter = FormattedChapter()
        chapter.paragraph(
            "The sign by the door said ", marked: "مرحبا", name: "struck", .strikethrough, after: " in green paint.")
        let text = Fixture.formatted(chapter.content, theme: .dark)
        let pages = await PageLayoutEngine().pagination(of: text, in: Fixture.phone).pages
        let frame = PageFrame(text: text, page: try #require(pages.first), spec: Fixture.phone)
        let struck = chapter.range("struck")
        let index = try #require(frame.lines.firstIndex { $0.range.contains(struck.lowerBound) })
        let line = frame.ctLines[index]
        let local = NSRange((struck.lowerBound - frame.stringStart)..<(struck.upperBound - frame.stringStart))
        let run = try #require(Self.runs(of: line, in: local).first)
        var positions = [CGPoint](repeating: .zero, count: CTRunGetGlyphCount(run))
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
        // Its glyphs' span on the page: from the leftmost, whichever way the run goes.
        let left = frame.textRect.minX + frame.origins[index].x + (positions.map(\.x).min() ?? 0)
        let span = left..<(left + width)
        #expect(span.upperBound - span.lowerBound > 20)
        // Struck lines alone, in the column's coordinates, as `drawText` draws them.
        let black = ReaderColor(hex: 0x000000)
        let drawn = BookColorsOnMarksTests.Drawn(size: frame.pageSize, background: black) { context in
            frame.moveToColumn(context)
            frame.drawStrikethroughs(in: context)
        }
        let scale = BookColorsOnMarksTests.scale
        let rows = Int(frame.lines[index].rect.minY * scale)..<Int(frame.lines[index].rect.maxY * scale)
        let columns = Int((span.lowerBound + 1) * scale)..<Int((span.upperBound - 1) * scale)
        let struckRows = rows.filter { y in columns.allSatisfy { drawn.pixel(x: $0, y: y) != black } }
        #expect(!struckRows.isEmpty)
        // Nothing struck outside the word on that line.
        let outside = Int((span.upperBound + 3) * scale)..<Int((span.upperBound + 30) * scale)
        #expect(struckRows.allSatisfy { y in outside.allSatisfy { drawn.pixel(x: $0, y: y) == black } })
    }
}
