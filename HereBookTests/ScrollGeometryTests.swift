import CoreGraphics
import CoreModel
import ListeningCoordinator
import ReaderLayout
import Testing
import UIKit
@testable import HereBook

/// Where the scrolling reader's text goes and what is on screen, on an iPhone 17 in
/// portrait (402 × 874 points, safe area 62 above and 34 below, margins 20).
struct ScrollGeometryTests {
    private let geometry = ScrollGeometry(
        page: PageGeometry(
            size: CGSize(width: 402, height: 874), safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
            margin: 20),
        readingTop: 62)

    /// A chapter of `count` lines, each 24 points tall and 6 apart (line i's top at 30i),
    /// of 10 characters each.
    private func column(lines count: Int) -> ChapterColumn {
        let lines = (0..<count).map { index in
            let top = CGFloat(index) * 30
            return ColumnLine(range: (index * 10)..<(index * 10 + 10), top: top, bottom: top + 24, baseline: top + 19)
        }
        return ChapterColumn(lines: lines, chapterLength: count * 10, lineSpacing: 6, paragraphGap: 20)
    }

    private func extent(_ column: ChapterColumn) -> ScrollStrip.Extent {
        ScrollStrip.Extent(
            columnTop: column.top, columnBottom: column.bottom, lead: geometry.lead, tail: geometry.tail)
    }

    /// Chapter 0 alone: its first line's top at strip y 74, its tail ending at 3,130.
    private var one: (strip: ScrollStrip, columns: [Int: ChapterColumn]) {
        let column = column(lines: 100)
        var strip = ScrollStrip()
        strip.reset(chapter: 0, extent(column))
        return (strip, [0: column])
    }

    /// Chapters 0 and 1, of 100 lines each.
    private var two: (strip: ScrollStrip, columns: [Int: ChapterColumn]) {
        var (strip, columns) = one
        columns[1] = column(lines: 100)
        strip.append(chapter: 1, extent(column(lines: 100)))
        return (strip, columns)
    }

    private func place(_ offset: CGFloat, in setup: (strip: ScrollStrip, columns: [Int: ChapterColumn])) -> TextPosition? {
        geometry.place(in: setup.strip, columns: setup.columns, offset: offset)
    }

    private func sentence(chapter: Int = 0, _ range: Range<Int>) -> ListeningMark {
        ListeningMark(HighlightedSentence(chapterIndex: chapter, sentenceIndex: 0, utf16Range: range))
    }

    @Test func theLeadClearsTheIslandAndTheTailTheHomeIndicator() {
        #expect(geometry.lead == 74)
        #expect(geometry.tail == 62)
        #expect(geometry.band == CGRect(x: 20, y: 74, width: 362, height: 738))
        #expect(geometry.screen == 874)
    }

    @Test func atTheChaptersTopThePlaceIsItsStart() {
        #expect(place(0, in: one) == TextPosition(chapterIndex: 0, utf16Offset: 0))
    }

    @Test func aLinePartlyAboveTheReadingTopIsReadPast() {
        // Line 3's top (strip 164) is 2 points above the reading top.
        #expect(place(104, in: one) == TextPosition(chapterIndex: 0, utf16Offset: 40))
    }

    @Test func halfAPointAboveTheReadingTopStillCounts() {
        // Line 4's top is at strip 194.
        #expect(place(194 - 62 + 0.4, in: one) == TextPosition(chapterIndex: 0, utf16Offset: 40))
        #expect(place(194 - 62 + 0.6, in: one) == TextPosition(chapterIndex: 0, utf16Offset: 50))
    }

    @Test func aReadingTopInATailOrALeadIsTheNextChaptersStart() throws {
        let setup = two
        let tailTop = try #require(setup.strip.block(chapter: 0)).stripY(setup.columns[0]!.bottom)
        #expect(place(tailTop + 20 - 62, in: setup) == TextPosition(chapterIndex: 1, utf16Offset: 0))
        let next = try #require(setup.strip.block(chapter: 1))
        #expect(place(next.top + 20 - 62, in: setup) == TextPosition(chapterIndex: 1, utf16Offset: 0))
    }

    @Test func atTheBooksEndThePlaceIsTheLastLine() {
        // Past the last line, with no chapter below.
        #expect(place(3_100 - 62, in: one) == TextPosition(chapterIndex: 0, utf16Offset: 990))
    }

    @Test func theAnchorsOffsetFindsTheAnchorAgain() throws {
        let setup = two
        for offset in [10, 240, 500, 750] {
            for chapter in [0, 1] {
                let position = TextPosition(chapterIndex: chapter, utf16Offset: offset)
                let anchored = try #require(geometry.anchorOffset(for: position, in: setup.strip, columns: setup.columns))
                #expect(place(anchored, in: setup)?.chapterIndex == chapter)
                #expect(place(anchored, in: setup)?.utf16Offset == offset / 10 * 10)
            }
        }
    }

    @Test func theAnchorsLineIsAtTheBandsTop() throws {
        let setup = one
        let offset = try #require(
            geometry.anchorOffset(for: TextPosition(chapterIndex: 0, utf16Offset: 505), in: setup.strip, columns: setup.columns))
        // Line 50's top is at strip 74 + 1,500.
        #expect(74 + 1_500 - offset == geometry.band.minY)
    }

    @Test func aJumpInTheFirstBandShowsTheChaptersTop() {
        let setup = two
        #expect(geometry.jumpOffset(to: TextPosition(chapterIndex: 0, utf16Offset: 50), in: setup.strip, columns: setup.columns) == 0)
        let second = setup.strip.block(chapter: 1)!
        #expect(
            geometry.jumpOffset(to: TextPosition(chapterIndex: 1, utf16Offset: 30), in: setup.strip, columns: setup.columns)
                == second.top.rounded())
    }

    @Test func aJumpFurtherPutsTheLineAtTheBandsTopAndClamps() {
        let setup = one
        #expect(geometry.jumpOffset(to: TextPosition(chapterIndex: 0, utf16Offset: 500), in: setup.strip, columns: setup.columns) == 1_500)
        // The last line cannot reach the band's top: the chapter's end is shown.
        #expect(geometry.jumpOffset(to: TextPosition(chapterIndex: 0, utf16Offset: 995), in: setup.strip, columns: setup.columns) == CGFloat(3_130 - 874))
        #expect(geometry.jumpOffset(to: TextPosition(chapterIndex: 3, utf16Offset: 0), in: setup.strip, columns: setup.columns) == nil)
    }

    @Test func followingPutsTheSentenceAFifthDownTheBand() throws {
        let setup = one
        let offset = try #require(geometry.followOffset(for: sentence(500..<520), in: setup.strip, columns: setup.columns))
        let lineTop = 74 + 1_500 - offset
        #expect(abs(lineTop - (geometry.band.minY + 0.2 * geometry.band.height)) <= 0.5)
        #expect(geometry.isShowing(sentence(500..<520), entirely: true, in: setup.strip, columns: setup.columns, offset: offset))
    }

    @Test func aSentenceIsShownEntirelyOrPartly() {
        let setup = one
        let mark = sentence(500..<520)
        // Lines 50 and 51: strip 1,574 to 1,628.
        #expect(geometry.isShowing(mark, entirely: true, in: setup.strip, columns: setup.columns, offset: 1_400))
        #expect(!geometry.isShowing(mark, entirely: true, in: setup.strip, columns: setup.columns, offset: 1_520))
        #expect(geometry.isShowing(mark, entirely: false, in: setup.strip, columns: setup.columns, offset: 1_520))
        #expect(!geometry.isShowing(mark, entirely: true, in: setup.strip, columns: setup.columns, offset: 800))
        #expect(geometry.isShowing(mark, entirely: false, in: setup.strip, columns: setup.columns, offset: 800))
        #expect(!geometry.isShowing(mark, entirely: false, in: setup.strip, columns: setup.columns, offset: 2_000))
        #expect(!geometry.isShowing(sentence(chapter: 2, 0..<10), entirely: false, in: setup.strip, columns: setup.columns, offset: 0))
    }

    @Test func aSentenceTallerThanTheBandIsShownByItsFirstBand() {
        let setup = one
        // Lines 30 to 79: taller than the band. At the band's top, and where following
        // leaves it, it is as shown as it can be.
        let long = sentence(300..<800)
        let offset = 74 + 900 - geometry.band.minY
        #expect(geometry.isShowing(long, entirely: true, in: setup.strip, columns: setup.columns, offset: offset))
        let followed = geometry.followOffset(for: long, in: setup.strip, columns: setup.columns)
        #expect(followed.map { geometry.isShowing(long, entirely: true, in: setup.strip, columns: setup.columns, offset: $0) } == true)
        #expect(!geometry.isShowing(long, entirely: true, in: setup.strip, columns: setup.columns, offset: offset - 200))
    }

    @Test func theVisibleOffsetsAreTheLinesWhollyInTheBand() {
        let setup = one
        // Lines 0 to 23 end at or above the band's bottom (812).
        #expect(geometry.visibleOffsets(in: setup.strip, columns: setup.columns, offset: 0) == 0...239)
        #expect(geometry.visibleOffsets(in: setup.strip, columns: setup.columns, offset: 104) == 40...279)
    }

    // MARK: - Chapters without text, parts that run on

    /// An empty page of an EPUB: a complete column without lines, shown from its top.
    @Test func aChapterWithoutTextIsShownFromItsTop() throws {
        var (strip, columns) = one
        let empty = ChapterColumn(lines: [], chapterLength: 0, lineSpacing: 6)
        columns[1] = empty
        strip.append(chapter: 1, geometry.extent(of: empty))
        let block = try #require(strip.block(chapter: 1))
        #expect(block.bottom - block.top == geometry.lead + geometry.tail)
        let position = TextPosition(chapterIndex: 1, utf16Offset: 0)
        let top = geometry.clamped(block.top.rounded(), in: strip)
        #expect(geometry.jumpOffset(to: position, in: strip, columns: columns) == top)
        #expect(geometry.anchorOffset(for: position, in: strip, columns: columns) == top)
        #expect(geometry.followOffset(for: sentence(chapter: 1, 0..<0), in: strip, columns: columns) == top)
        // Alone in the strip, it is the place wherever the text is.
        var alone = ScrollStrip()
        alone.reset(chapter: 1, geometry.extent(of: empty))
        #expect(geometry.place(in: alone, columns: [1: empty], offset: 0) == position)
        #expect(geometry.visibleOffsets(in: alone, columns: [1: empty], offset: 0) == nil)
        #expect(geometry.jumpOffset(to: position, in: alone, columns: [1: empty]) == 0)
        // Not laid out yet: nothing to show.
        let unknown = ChapterColumn(lines: [], chapterLength: 40, lineSpacing: 6)
        #expect(geometry.jumpOffset(to: TextPosition(chapterIndex: 1), in: alone, columns: [1: unknown]) == nil)
    }

    /// A TXT part running on from the chapter above: no tail and lead between them, only
    /// a paragraph's spacing, so the two read as one text.
    @Test func aPartRunsOnAfterAParagraphsSpacing() throws {
        let column = column(lines: 100)
        #expect(geometry.extent(of: column) == extent(column))
        let above = geometry.extent(of: column, joinedBelow: true)
        let below = geometry.extent(of: column, joinedAbove: true)
        #expect(above.tail == 0 && above.lead == geometry.lead)
        #expect(below.lead == column.paragraphGap && below.tail == geometry.tail)
        var strip = ScrollStrip()
        strip.reset(chapter: 0, above)
        strip.append(chapter: 1, below)
        let first = try #require(strip.block(chapter: 0))
        let second = try #require(strip.block(chapter: 1))
        let gap = second.stripY(column.lines[0].top) - first.stripY(column.lines[99].bottom)
        #expect(gap >= column.paragraphGap && gap < column.paragraphGap + 1)
        // A jump to the part's start puts its first line at the band's top, as a line in
        // the middle of a chapter: the part above shows above it.
        let columns = [0: column, 1: column]
        let jump = try #require(geometry.jumpOffset(to: TextPosition(chapterIndex: 1), in: strip, columns: columns))
        #expect(second.stripY(column.lines[0].top) - jump == geometry.band.minY)
        // Reading on from the part above reaches the part's start.
        let lastLine = first.stripY(column.lines[99].top)
        #expect(place(lastLine + 1 - 62, in: (strip, columns)) == TextPosition(chapterIndex: 1, utf16Offset: 0))
    }

    // MARK: - VoiceOver's bands

    /// Scrolling on by bands from the top of two chapters reads every line once: each band
    /// begins with the line after the last one the band before read, across the first
    /// chapter's tail and the second's lead too, until the strip's end.
    @Test func bandsForwardReadEveryLineOnce() throws {
        let setup = two
        var offset: CGFloat = 0
        var read: [(chapter: Int, line: Int)] = []
        var bands = 0
        while true {
            let lines = geometry.readingLines(in: setup.strip, columns: setup.columns, offset: offset)
            #expect(!lines.isEmpty)
            let new = lines.filter { line in !read.contains { $0 == line } }
            // The last band is held at the strip's end: it may begin with lines read.
            if let first = new.first, let last = read.last {
                #expect(first.chapter * 100 + first.line == last.chapter * 100 + last.line + 1, "band \(bands)")
            }
            read += new
            bands += 1
            guard let next = geometry.bandForward(from: offset, in: setup.strip, columns: setup.columns) else { break }
            #expect(next > offset)
            offset = next
        }
        #expect(read.count == 200)
        #expect(read.first! == (0, 0) && read.last! == (1, 99))
        #expect(bands >= 8)
        #expect(geometry.bandForward(from: offset, in: setup.strip, columns: setup.columns) == nil)
    }

    /// Back by bands from the strip's end: each band ends with the line before the first
    /// one the band after it read, until the first line is read.
    @Test func bandsBackwardReadEveryLineOnce() throws {
        let setup = two
        var offset = geometry.clamped(.greatestFiniteMagnitude, in: setup.strip)
        var read: [(chapter: Int, line: Int)] = []
        while true {
            let lines = geometry.readingLines(in: setup.strip, columns: setup.columns, offset: offset)
            let new = lines.filter { line in !read.contains { $0 == line } }
            if let last = new.last, let first = read.first {
                #expect(last.chapter * 100 + last.line + 1 == first.chapter * 100 + first.line)
            }
            read = new + read
            guard let next = geometry.bandBackward(from: offset, in: setup.strip, columns: setup.columns) else { break }
            #expect(next < offset)
            offset = next
        }
        // The first line is in the band: nothing is left above to read.
        #expect(offset < geometry.lead - geometry.readingTop)
        #expect(read.count == 200)
    }

    @Test func offsetsAreClampedToTheStrip() {
        let setup = one
        #expect(geometry.clamped(-20, in: setup.strip) == 0)
        #expect(geometry.clamped(5_000, in: setup.strip) == CGFloat(3_130 - 874))
        #expect(geometry.clamped(1_000, in: setup.strip) == 1_000)
    }
}
