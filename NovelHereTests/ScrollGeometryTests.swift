import CoreGraphics
import CoreModel
import ListeningCoordinator
import ReaderLayout
import Testing
import UIKit
@testable import NovelHere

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

    /// The first block's top is in [0, 1): a reading top in that gap is still the first
    /// chapter's, never the strip's last (iPhone landscape reads from the screen's top).
    @Test func aReadingTopAboveTheFirstBlockIsTheFirstChapters() throws {
        let atTop = ScrollGeometry(page: geometry.page, readingTop: 0)
        let column = column(lines: 100)
        let lead = ScrollStrip.Extent(columnTop: column.top, columnBottom: column.bottom, lead: 74.5, tail: 62)
        var strip = ScrollStrip()
        strip.reset(chapter: 0, lead)
        strip.append(chapter: 1, extent(column))
        let first = try #require(strip.blocks.first)
        #expect(first.top == 0.5)
        let columns = [0: column, 1: column]
        #expect(atTop.place(in: strip, columns: columns, offset: 0.75) == TextPosition(chapterIndex: 0, utf16Offset: 0))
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

    /// Decision 121, review R4: after a change of the book's text the place's line is shown
    /// where it stood, not snapped to the band's top. At rest the reading top usually cuts a
    /// line, so a new layout's own offset (`anchorOffset`) would move the text by the part
    /// cut off; the line's screen y, taken in the strip of before, moves nothing.
    @Test func aLineShownAtTheScreenYItHadDoesNotMove() throws {
        let setup = one
        // At rest a quarter point past 104: line 3 (strip 164) is cut by the reading top,
        // and the place is line 4 (strip 194), 27.75 points below the reading top.
        let offset: CGFloat = 104.25
        let position = try #require(place(offset, in: setup))
        #expect(position == TextPosition(chapterIndex: 0, utf16Offset: 40))
        let lineY = try #require(geometry.lineY(of: position, in: setup.strip, columns: setup.columns, offset: offset))
        #expect(lineY == 89.75)
        // The same text laid out again: the very offset, where a layout's own is 15.75 on.
        #expect(geometry.offset(showing: position, lineAt: lineY, in: setup.strip, columns: setup.columns) == offset)
        #expect(geometry.anchorOffset(for: position, in: setup.strip, columns: setup.columns) == 120)
        // A replacement took a line's worth of text away above the place: the place is the
        // line before now (offset 30, strip 164), shown at the same screen y.
        let moved = TextPosition(chapterIndex: 0, utf16Offset: 30)
        let after = try #require(geometry.offset(showing: moved, lineAt: lineY, in: setup.strip, columns: setup.columns))
        #expect(after == 74.25)
        #expect(geometry.lineY(of: moved, in: setup.strip, columns: setup.columns, offset: after) == lineY)
    }

    /// A kept jump's line stands wherever the jump put it (a chapter opened at its top has
    /// its place's line down the screen), and the strip's ends and the room under it bound
    /// the offset as they bound every other.
    @Test func aLinesScreenYIsKeptAsFarAsTheStripAllows() throws {
        let setup = two
        // Chapter 1 opened at its top: its third line is the place, 134 points down the screen.
        let top = try #require(setup.strip.block(chapter: 1)).top
        let position = TextPosition(chapterIndex: 1, utf16Offset: 25)
        let lineY = try #require(geometry.lineY(of: position, in: setup.strip, columns: setup.columns, offset: top))
        #expect(lineY == 134)
        #expect(geometry.offset(showing: position, lineAt: lineY, in: setup.strip, columns: setup.columns) == top)
        // Alone in a new strip, the same chapter at its top again.
        var alone = ScrollStrip()
        alone.reset(chapter: 1, extent(column(lines: 100)))
        let columns = [1: column(lines: 100)]
        #expect(geometry.offset(showing: position, lineAt: lineY, in: alone, columns: columns) == 0)
        // No strip is scrolled past its top, nor past its end but for the room under it.
        #expect(geometry.offset(showing: position, lineAt: 500, in: alone, columns: columns) == 0)
        let last = TextPosition(chapterIndex: 1, utf16Offset: 995)
        #expect(geometry.offset(showing: last, lineAt: 100, in: alone, columns: columns) == 2_256)
        #expect(geometry.offset(showing: last, lineAt: 100, in: alone, columns: columns, room: 40) == 2_296)
        // A line not laid out, and a chapter not in the strip, have no y.
        #expect(geometry.lineY(of: TextPosition(chapterIndex: 3), in: alone, columns: columns, offset: 0) == nil)
        #expect(geometry.offset(showing: TextPosition(chapterIndex: 3), lineAt: 80, in: alone, columns: columns) == nil)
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

    // MARK: - Read-along (requests-10, decision 64)

    /// The bands of an iPhone 18 Pro in portrait: the bars hidden, shown, and shown with the
    /// reader's compact player.
    private let hidden: Range<CGFloat> = 62..<840
    private let bars: Range<CGFloat> = 116..<778
    private let compact: Range<CGFloat> = 116..<580

    private func followOffset(
        _ mark: ListeningMark, band: Range<CGFloat>, in setup: (strip: ScrollStrip, columns: [Int: ChapterColumn])
    ) -> CGFloat? {
        geometry.followOffset(for: mark, in: setup.strip, columns: setup.columns, band: band)
    }

    private func span(
        _ mark: ListeningMark, at offset: CGFloat, in setup: (strip: ScrollStrip, columns: [Int: ChapterColumn])
    ) -> ClosedRange<CGFloat>? {
        geometry.screenSpan(of: mark, in: setup.strip, columns: setup.columns, offset: offset)
    }

    /// The sentence's first line on the follow line, a fifth of the way down the band, to
    /// within half a point (offsets are whole points).
    @Test func followingPutsTheFirstLineOnTheLine() throws {
        let setup = one
        let mark = sentence(500..<520)
        // Line 50's top is at strip 1,574.
        let whole = try #require(followOffset(mark, band: hidden, in: setup))
        #expect(whole == 1_356)
        #expect(abs(1_574 - whole - 217.6) <= 0.5)
        let shown = try #require(followOffset(mark, band: bars, in: setup))
        #expect(abs(1_574 - shown - 248.4) <= 0.5)
        let player = try #require(followOffset(mark, band: compact, in: setup))
        #expect(player == 1_365)
        #expect(abs(1_574 - player - 208.8) <= 0.5)
    }

    /// Lines 50 and 51 (strip 1,574 to 1,628) on screen; nil for a chapter not in the strip.
    @Test func theScreenSpanIsTheSentencesLines() {
        let setup = one
        #expect(span(sentence(500..<520), at: 1_356, in: setup) == 218...272)
        // One line.
        #expect(span(sentence(500..<505), at: 1_356, in: setup) == 218...242)
        #expect(span(sentence(chapter: 2, 0..<10), at: 0, in: setup) == nil)
    }

    /// A sentence starting on the line, or between the band's top and the line, is left where
    /// it is (a backward skip is never pulled down).
    @Test func aSentenceOnTheLineOrAboveIsLeftWhereItIs() throws {
        let setup = one
        let mark = sentence(500..<520)
        for offset: CGFloat in [1_356, 1_386] {
            let lines = try #require(span(mark, at: offset, in: setup))
            #expect(!FollowLine.needsMove(top: lines.lowerBound, bottom: lines.upperBound, in: hidden, style: .continuous))
        }
        // Above the band: brought down to the line.
        let above = try #require(span(mark, at: 1_600, in: setup))
        #expect(FollowLine.needsMove(top: above.lowerBound, bottom: above.upperBound, in: hidden, style: .continuous))
    }

    /// A sentence starting a line lower than the line moves the text up a line.
    @Test func aSentenceOneLineLowerMovesOneLine() throws {
        let setup = one
        let mark = sentence(500..<520)
        let lines = try #require(span(mark, at: 1_326, in: setup))
        #expect(lines.lowerBound == 248)
        #expect(FollowLine.needsMove(top: lines.lowerBound, bottom: lines.upperBound, in: hidden, style: .continuous))
        #expect(followOffset(mark, band: hidden, in: setup) == CGFloat(1_356))
    }

    @Test func aSentenceIsShownPartly() {
        let setup = one
        let mark = sentence(500..<520)
        // Lines 50 and 51: strip 1,574 to 1,628.
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_400))
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_520))
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 800))
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 2_000))
        #expect(!geometry.isShowing(sentence(chapter: 2, 0..<10), in: setup.strip, columns: setup.columns, offset: 0))
    }

    /// Partly on screen (requests-6 decisions 47, 54: Back to Listening Position shows only
    /// while no part of the sentence is) down to a single point of a line inside the safe
    /// band; a line only under the Dynamic Island or over the home indicator is off screen.
    @Test func aSentenceIsPartlyShownToTheLastPointOfTheSafeBand() {
        let setup = one
        let mark = sentence(500..<520)
        // The safe band: below the island (62), above the home indicator (874 - 34).
        #expect(geometry.safeBand == 62..<840)
        // Lines 50 and 51: strip 1,574 to 1,628.
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_628 - 62 - 1))
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_628 - 62))
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_574 - 840 + 1))
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_574 - 840))
    }

    /// With the bars shown, a sentence only behind the top bar or the bottom bar is off
    /// screen (decision 54), and following puts it clear of both.
    @Test func theBarsShownNarrowWhatIsOnScreen() throws {
        let setup = one
        let mark = sentence(500..<520)
        let bars: Range<CGFloat> = 110..<760
        // Screen 54 to 108: inside the safe band's top line, behind the top bar.
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_520))
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_520, readable: bars))
        // Screen 114 to 168: below the top bar.
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_460, readable: bars))
        // Screen 766 to 820: behind the bottom bar.
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 808, readable: bars))
        // Where following puts it is clear of both bars.
        let followed = try #require(followOffset(mark, band: bars, in: setup))
        let lines = try #require(span(mark, at: followed, in: setup))
        #expect(lines.lowerBound >= bars.lowerBound && lines.upperBound <= bars.upperBound)
        // And the player sheet: a sentence under it is off screen.
        #expect(!geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_574 - 580, readable: compact))
        #expect(geometry.isShowing(mark, in: setup.strip, columns: setup.columns, offset: 1_574 - 579, readable: compact))
    }

    // MARK: - The room under the strip's end (requests-10, the compact player)

    /// The book's last sentence (lines 98 and 99: strip 3,014 to 3,068) under the compact
    /// sheet (its top at 580): with no room the strip's end (2,256) keeps it under the sheet
    /// and Back to Listening Position's reveal would not move the text; with the sheet's
    /// room (812 − 580 + 12) following lifts its last line to 12 points above the sheet.
    @Test func theRoomLetsTheBooksLastLinesRiseAboveTheSheet() throws {
        let setup = one
        let last = sentence(980..<1_000)
        #expect(geometry.sheetRoom(sheetTop: nil) == 0)
        #expect(geometry.sheetRoom(sheetTop: 900) == 0)
        let room = geometry.sheetRoom(sheetTop: 580)
        #expect(room == 244)
        #expect(geometry.maxOffset(in: setup.strip) == 2_256)
        #expect(geometry.maxOffset(in: setup.strip, room: room) == 2_500)
        // No room: clamped at the strip's end, the sentence still under the sheet, and a
        // reveal from there moves nothing (the dead button this fixes).
        let clamped = try #require(followOffset(last, band: compact, in: setup))
        #expect(clamped == 2_256)
        #expect(!geometry.isShowing(last, in: setup.strip, columns: setup.columns, offset: clamped, readable: compact))
        #expect(!ScrollGeometry.moves(from: 2_256, to: clamped))
        // The sheet's room: lifted, its last line ending 12 points above the sheet.
        let lifted = try #require(
            geometry.followOffset(for: last, in: setup.strip, columns: setup.columns, band: compact, room: room))
        #expect(lifted == 2_500)
        #expect(span(last, at: lifted, in: setup) == 514...568)
        #expect(geometry.isShowing(last, in: setup.strip, columns: setup.columns, offset: lifted, readable: compact))
        #expect(ScrollGeometry.moves(from: 2_256, to: lifted))
        // Mid-book the room changes nothing.
        #expect(
            geometry.followOffset(for: sentence(500..<520), in: setup.strip, columns: setup.columns, band: compact, room: room)
                == 1_365)
        #expect(geometry.clamped(3_000, in: setup.strip, room: room) == 2_500)
    }

    /// A chapter short enough that its last line already ends above the sheet gets no room
    /// to scroll by (Scroll, one chapter).
    @Test func aShortChapterNeedsNoRoom() {
        let short = column(lines: 12)
        var strip = ScrollStrip()
        strip.reset(chapter: 0, extent(short))
        #expect(strip.height == 490)
        #expect(geometry.maxOffset(in: strip, room: geometry.sheetRoom(sheetTop: 580)) == 0)
        // Under a sheet at 400 its last line (428) needs 40 points: 812 − 400 + 12 − 384.
        #expect(geometry.maxOffset(in: strip, room: geometry.sheetRoom(sheetTop: 400)) == 40)
    }

    /// The sheet gone large or away: the room stays as far as the text uses it, so nothing
    /// moves (no jump), and goes as the text rests higher; an offset pulled above the top
    /// keeps none.
    @Test func theRoomTheSheetLeavesGoesOnlyAsTheTextAllows() {
        let strip = one.strip
        #expect(geometry.room(sheetRoom: 0, keeping: 2_500, in: strip) == 244)
        #expect(geometry.maxOffset(in: strip, room: 244) == 2_500)
        #expect(geometry.room(sheetRoom: 0, keeping: 2_400, in: strip) == 144)
        #expect(geometry.room(sheetRoom: 0, keeping: 2_256, in: strip) == 0)
        #expect(geometry.room(sheetRoom: 0, keeping: 1_000, in: strip) == 0)
        #expect(geometry.room(sheetRoom: 0, keeping: -30, in: strip) == 0)
        // At the scroll view's own end (pixel-rounded), no room.
        #expect(geometry.room(sheetRoom: 0, keeping: 2_256.33, in: strip) == 0)
        // A glide's offset on the pixel grid stays reachable.
        let kept = geometry.room(sheetRoom: 0, keeping: 2_400 + 1.0 / 3, in: strip)
        #expect(geometry.maxOffset(in: strip, room: kept) >= 2_400 + 1.0 / 3)
        // With the sheet up, its own room at least.
        #expect(geometry.room(sheetRoom: 244, keeping: 1_000, in: strip) == 244)
        #expect(geometry.room(sheetRoom: 244, keeping: 2_600, in: strip) == 344)
    }

    /// At the book's start, a chapter's title under the top bar (line 0 at 74, the bars'
    /// band starting at 116): the strip's top keeps it there, so Back to Listening Position
    /// would move nothing and does not show.
    @Test func atTheBooksStartATitleUnderTheTopBarIsAsHighAsItGoes() throws {
        let setup = one
        let title = sentence(0..<10)
        #expect(!geometry.isShowing(title, in: setup.strip, columns: setup.columns, offset: 0, readable: bars))
        let offset = try #require(followOffset(title, band: bars, in: setup))
        #expect(offset == 0)
        #expect(!ScrollGeometry.moves(from: 0, to: offset))
        // Not laid out where the text is: the reveal reads it first, so it moves.
        #expect(ScrollGeometry.moves(from: 0, to: nil))
        #expect(!ScrollGeometry.moves(from: 100, to: 100.4))
        #expect(ScrollGeometry.moves(from: 100, to: 100.5))
    }

    /// A sentence too tall to end above the band's bottom from the line is raised until it
    /// ends 12 points above it, never higher than 12 points below the band's top.
    @Test func aTallSentenceIsRaisedToFitTheBand() throws {
        let setup = one
        // Lines 50 to 63: 414 tall, first line at 154.
        let raised = try #require(followOffset(sentence(500..<640), band: compact, in: setup))
        #expect(1_574 - raised == 154)
        // Lines 30 to 79: taller than the band, first line at 128 (the band's top and 12).
        let long = try #require(followOffset(sentence(300..<800), band: compact, in: setup))
        #expect(974 - long == 128)
        // Lines 50 to 59: 294 tall, it fits below the line.
        let fits = try #require(followOffset(sentence(500..<600), band: compact, in: setup))
        #expect(abs(1_574 - fits - 208.8) <= 0.5)
    }

    // MARK: - Play on the follow line (decision 93)

    /// Prose for Play's line: 10 paragraphs of 6 lines of 20 characters, each line 40 points
    /// tall and 48 apart, 20 more between paragraphs (paragraph p's line i at 48(6p + i) + 20p
    /// in its column).
    private func prose() -> ChapterColumn {
        var lines: [ColumnLine] = []
        for paragraph in 0..<10 {
            for line in 0..<6 {
                let index = paragraph * 6 + line
                let top = CGFloat(index) * 48 + CGFloat(paragraph) * 20
                lines.append(ColumnLine(range: (index * 20)..<(index * 20 + 20), top: top, bottom: top + 40, baseline: top + 32))
            }
        }
        return ChapterColumn(lines: lines, chapterLength: 1_200, lineSpacing: 8, paragraphGap: 28)
    }

    /// The prose's sentences, as listening finds the one holding an offset (`SentenceSplitter`,
    /// `index(containing:)`): each paragraph's (120 characters) start at 0, 50, 75 and 95, on
    /// its first line and mid-line on its third, fourth and fifth; its second and sixth lines
    /// hold no start. Every paragraph but the chapter's last ends with a "\n", its last line's
    /// last character, which no sentence holds: the next paragraph's first sentence is given
    /// for it.
    private func proseSentence(_ offset: Int) -> Range<Int>? {
        guard offset >= 0, offset < 1_200 else { return nil }
        let paragraph = offset / 120 * 120
        let end = paragraph + 120 < 1_200 ? paragraph + 119 : paragraph + 120
        if offset >= end { return proseSentence(paragraph + 120) }
        let starts = [0, 50, 75, 95].map { paragraph + $0 } + [end]
        guard let index = starts.lastIndex(where: { $0 <= offset }) else { return nil }
        return starts[index]..<starts[index + 1]
    }

    /// The prose's sentences are listening's own: `SentenceSplitter` over a text of the
    /// prose's paragraphs (sentences of 50, 25, 20 and 24 or 25 characters, each paragraph but
    /// the last ending with "\n") holds each offset in the sentence `proseSentence` gives.
    @Test func theProseModelIsListeningsSentences() throws {
        func sentence(_ letter: String, _ length: Int, last: Bool) -> String {
            last ? letter + String(repeating: "a", count: length - 2) + "."
                : letter + String(repeating: "a", count: length - 3) + ". "
        }
        var text = ""
        for paragraph in 0..<10 {
            let breaks = paragraph < 9
            text += sentence("A", 50, last: false) + sentence("B", 25, last: false) + sentence("C", 20, last: false)
            text += sentence("D", breaks ? 24 : 25, last: true) + (breaks ? "\n" : "")
        }
        #expect(text.utf16.count == 1_200)
        let sentences = SentenceSplitter().sentences(in: text)
        #expect(sentences.count == 40)
        for offset in 0..<1_200 {
            let index = try #require(sentences.index(containing: offset))
            #expect(sentences[index].range == proseSentence(offset), "offset \(offset)")
        }
    }

    /// Chapters 0 and 1 of prose: chapter 0's line i of paragraph p at strip y
    /// 74 + 48(6p + i) + 20p (its last line at 3,086), chapter 1's first line at 3,262.
    private var proseStrip: (strip: ScrollStrip, columns: [Int: ChapterColumn]) {
        let column = prose()
        var strip = ScrollStrip()
        strip.reset(chapter: 0, extent(column))
        strip.append(chapter: 1, extent(column))
        return (strip, [0: column, 1: column])
    }

    private func playPlace(
        _ offset: CGFloat, band: Range<CGFloat>, in setup: (strip: ScrollStrip, columns: [Int: ChapterColumn])
    ) -> ReaderPlayPlace? {
        geometry.playPlace(in: setup.strip, columns: setup.columns, offset: offset, band: band)
    }

    /// Where Play starts: the first sentence that starts on the line, else the one holding it.
    private func playStart(
        _ offset: CGFloat, band: Range<CGFloat>, in setup: (strip: ScrollStrip, columns: [Int: ChapterColumn])
    ) async -> TextPosition? {
        guard let play = playPlace(offset, band: band, in: setup) else { return nil }
        return await ReaderPlayStart.start(play, page: nil) { proseSentence($0) }
    }

    /// The follow line crosses a line whose first character is mid-sentence, and a sentence
    /// starts on it: that line, and that sentence, not the one before it (Stop then Play
    /// walked one sentence back) nor the line below (Play moved the text up to it).
    @Test func playStartsOnTheLineTheFollowLineCrosses() async throws {
        let setup = proseStrip
        // Paragraph 3's third line (400 to 419) at strip 1,094 to 1,134; the follow line at
        // strip 1,117.6 (bars hidden) and 1,118.4 (shown).
        for (offset, band) in [(CGFloat(900), hidden), (870, bars)] {
            let play = try #require(playPlace(offset, band: band, in: setup))
            #expect(play.line == 400...419)
            #expect(play.position == TextPosition(chapterIndex: 0, utf16Offset: 400))
            #expect(await playStart(offset, band: band, in: setup) == TextPosition(chapterIndex: 0, utf16Offset: 410))
        }
    }

    /// The follow line on a paragraph's last line, or a chapter's above the next chapter's
    /// heading: the sentence on that line, not the next paragraph or the heading. The
    /// paragraph's line ends with its "\n" (at 479), which no sentence holds: Play starting
    /// there would play the next paragraph's first sentence, below the follow line.
    @Test func onALastLinePlayStartsThereNotBelow() async throws {
        let setup = proseStrip
        // Paragraph 3's last line (460 to 479) at strip 1,238; paragraph 4 starts at 1,306.
        let paragraph = try #require(playPlace(1_040, band: hidden, in: setup))
        #expect(paragraph.line == 460...479)
        let start = try #require(await playStart(1_040, band: hidden, in: setup))
        #expect(start.chapterIndex == 0 && proseSentence(start.utf16Offset) == 455..<479)
        // Chapter 0's last line (1,180 to 1,199) at strip 3,086; chapter 1's heading at 3,262.
        let chapter = try #require(playPlace(2_890, band: hidden, in: setup))
        #expect(chapter.position == TextPosition(chapterIndex: 0, utf16Offset: 1_180))
        #expect(chapter.line == 1_180...1_199)
        let last = try #require(await playStart(2_890, band: hidden, in: setup))
        #expect(last.chapterIndex == 0 && proseSentence(last.utf16Offset) == 1_175..<1_200)
    }

    /// The follow line in a paragraph's spacing or a chapter's lead: the line above it, so
    /// long as that line is in the band; one under the Dynamic Island (or the top bar) is not
    /// read there, and the next chapter's first line is.
    @Test func inAGapPlayTakesTheLineAbove() throws {
        let setup = proseStrip
        // Between paragraph 3's last line (bottom 1,278) and paragraph 4's first (top 1,306).
        #expect(playPlace(1_067, band: hidden, in: setup)?.line == 460...479)
        // Within the reveal's slack (8 points) above paragraph 4's first line: that line.
        #expect(playPlace(1_300 - 217, band: hidden, in: setup)?.line == 480...499)
        // Early in chapter 1's lead (from 3,188): chapter 0's last line, in the band.
        let early = try #require(playPlace(2_982, band: hidden, in: setup))
        #expect(early.position == TextPosition(chapterIndex: 0, utf16Offset: 1_180))
        // Late in it: chapter 0's last line is above the band's top (3,032 + 62); chapter 1's.
        let late = try #require(playPlace(3_032, band: hidden, in: setup))
        #expect(late.position == TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(late.line == 0...19)
    }

    /// Play's reveal leaves the text where it is (decision 93): wherever the follow line is in
    /// a chapter, the sentence Play starts at needs no move (`FollowLine.needsMove`).
    @Test func playsRevealNeverMovesTheTextInAChapter() async throws {
        let setup = proseStrip
        for band in [hidden, bars] {
            // The follow line from chapter 0's top to its last line's bottom (3,126).
            for offset in stride(from: CGFloat(1), through: 3_126 - FollowLine.line(in: band), by: 3) {
                let start = try #require(await playStart(offset, band: band, in: setup))
                let range = try #require(proseSentence(start.utf16Offset))
                #expect(start.chapterIndex == 0 && range.lowerBound <= start.utf16Offset)
                let lines = try #require(span(sentence(range), at: offset, in: setup))
                #expect(
                    !FollowLine.needsMove(top: lines.lowerBound, bottom: lines.upperBound, in: band, style: .continuous),
                    "offset \(offset), band \(band), sentence \(range)")
            }
        }
    }

    /// Stop then Play stays on the sentence (decision 93): after following has put a sentence's
    /// first line on the follow line, Play there starts at that sentence again.
    @Test func stopThenPlayStaysOnTheFollowedSentence() async throws {
        let setup = proseStrip
        let starts = (0..<10).flatMap { paragraph in [0, 50, 75, 95].map { paragraph * 120 + $0 } }
        var checked = 0
        for band in [hidden, bars] {
            for start in starts {
                let range = try #require(proseSentence(start))
                let followed = try #require(followOffset(sentence(range), band: band, in: setup))
                let lines = try #require(span(sentence(range), at: followed, in: setup))
                // Not at the strip's ends, which stop the text short of the line.
                guard abs(lines.lowerBound - FollowLine.line(in: band)) <= 0.5 else { continue }
                checked += 1
                #expect(
                    await playStart(followed, band: band, in: setup) == TextPosition(chapterIndex: 0, utf16Offset: start),
                    "sentence \(range), band \(band)")
            }
        }
        #expect(checked >= 70)
    }

    /// Stop then Play with two sentences starting on the line following put on the follow
    /// line (decision 93): the line alone gives the first of them; the sentence listening
    /// stopped at, kept until the text moves (`ReaderModel.stoppedSentence`), gives itself.
    @Test func stopThenPlayWithTwoStartsOnTheLineStaysOnTheSentence() async throws {
        // One chapter of 50 lines of 20 characters, line i's top at 30i; line 20 (400 to 419)
        // holds the starts 405 and 415.
        let starts = [0, 100, 200, 300, 405, 415, 480, 560, 640, 720, 800, 880, 960, 1_000]
        func holding(_ offset: Int) -> Range<Int>? {
            guard let index = starts.lastIndex(where: { $0 <= offset }), index + 1 < starts.count else { return nil }
            return starts[index]..<starts[index + 1]
        }
        let lines = (0..<50).map { index in
            let top = CGFloat(index) * 30
            return ColumnLine(range: (index * 20)..<(index * 20 + 20), top: top, bottom: top + 24, baseline: top + 19)
        }
        let column = ChapterColumn(lines: lines, chapterLength: 1_000, lineSpacing: 6, paragraphGap: 20)
        var strip = ScrollStrip()
        strip.reset(chapter: 0, extent(column))
        let setup = (strip: strip, columns: [0: column])
        for (stopped, range) in [(405, 405..<415), (415, 415..<480)] {
            // Following has put the sentence's first line, line 20, on the follow line.
            let mark = sentence(range)
            let offset = try #require(followOffset(mark, band: hidden, in: setup))
            let shown = try #require(span(mark, at: offset, in: setup))
            #expect(abs(shown.lowerBound - FollowLine.line(in: hidden)) <= 0.5)
            let play = try #require(playPlace(offset, band: hidden, in: setup))
            #expect(play.line == 400...419)
            let position = TextPosition(chapterIndex: 0, utf16Offset: stopped)
            let start = await ReaderPlayStart.start(play, page: nil, stopped: position) { holding($0) }
            #expect(start == position, "Stop then Play started at \(start.utf16Offset), not \(stopped)")
            // Without it (the text moved since): the first sentence that starts on the line.
            let line = await ReaderPlayStart.start(play, page: nil) { holding($0) }
            #expect(line == TextPosition(chapterIndex: 0, utf16Offset: 405))
        }
    }

    /// Decision 121: while the strip's chapters are read again after a change of the book's
    /// text, the strip is the text of before and the place kept the new text's, so Play
    /// starts at the place, not on a line of the old strip.
    @Test func theStripOfTheTextOfBeforeGivesPlayNoLine() {
        #expect(ScrollPlayStart.isShown(stripIsLaidOut: true, hasTarget: false, checksText: false))
        #expect(!ScrollPlayStart.isShown(stripIsLaidOut: true, hasTarget: false, checksText: true))
        #expect(!ScrollPlayStart.isShown(stripIsLaidOut: true, hasTarget: true, checksText: false))
        #expect(!ScrollPlayStart.isShown(stripIsLaidOut: false, hasTarget: false, checksText: false))
        let place = TextPosition(chapterIndex: 1, utf16Offset: 700)
        let line = ReaderPlayPlace(position: TextPosition(chapterIndex: 1, utf16Offset: 1_000), line: 1_000...1_040)
        let checking = ScrollPlayStart.isShown(stripIsLaidOut: true, hasTarget: false, checksText: true)
        #expect(
            ScrollPlayStart.playPlace(kept: .layout, offset: 500, isShown: checking, place: place, line: nil)
                == ReaderPlayPlace(position: place))
        #expect(ScrollPlayStart.playPlace(kept: .layout, offset: 500, isShown: true, place: place, line: line) == line)
    }

    /// Play starts on the follow line unless the place is a jump's (contents, a bookmark, a
    /// search hit; kept until the text moves), the text is at the strip's top, or a chapter is
    /// on its way; a new layout's kept place (a rotation, the bars on an iPad) gives way to
    /// the follow line once its chapter shows.
    @Test func aNewLayoutsKeptPlaceGivesWayToTheFollowLine() {
        #expect(ScrollPlayStart.usesFollowLine(kept: nil, offset: 500, isShown: true))
        #expect(ScrollPlayStart.usesFollowLine(kept: .layout, offset: 500, isShown: true))
        #expect(!ScrollPlayStart.usesFollowLine(kept: .jump, offset: 500, isShown: true))
        // The new layout's chapter not shown yet: the place.
        #expect(!ScrollPlayStart.usesFollowLine(kept: .layout, offset: 500, isShown: false))
        // The strip's top, within half a point: the place.
        #expect(!ScrollPlayStart.usesFollowLine(kept: nil, offset: 0, isShown: true))
        #expect(!ScrollPlayStart.usesFollowLine(kept: nil, offset: ScrollGeometry.placeSlack, isShown: true))
        #expect(ScrollPlayStart.usesFollowLine(kept: nil, offset: 1, isShown: true))
    }

    /// Decision 118: the book's opening and a switch of the page turn keep the place as a jump
    /// does but are no jump: Play starts on the follow line once the text is shown. A jump's
    /// place stays a jump's when laid out again; a new layout of an opening's place does not
    /// make it one.
    @Test func anOpeningIsNoJump() {
        #expect(!ScrollPlayStart.keptJump(after: .opening, keptJumpBefore: nil))
        #expect(!ScrollPlayStart.keptJump(after: .opening, keptJumpBefore: true))
        #expect(ScrollPlayStart.keptJump(after: .jump, keptJumpBefore: nil))
        #expect(ScrollPlayStart.keptJump(after: .jump, keptJumpBefore: false))
        #expect(ScrollPlayStart.keptJump(after: .layout, keptJumpBefore: true))
        #expect(!ScrollPlayStart.keptJump(after: .layout, keptJumpBefore: false))
        #expect(!ScrollPlayStart.keptJump(after: .layout, keptJumpBefore: nil))
        // Opened mid-chapter, the text shown: on the follow line.
        let opened: ScrollPlayStart.Kept = ScrollPlayStart.keptJump(after: .opening, keptJumpBefore: nil) ? .jump : .layout
        #expect(ScrollPlayStart.usesFollowLine(kept: opened, offset: 500, isShown: true))
    }

    /// The book opens with its chapter alone in the strip, at the strip's top, where Play
    /// starts at the place; the chapter before joins above a moment later and the text, still
    /// on screen, leaves the strip's top: where Play starts may have moved (decision 118).
    @Test func aChapterJoinedAboveTheOpeningMovesWherePlayStarts() {
        let opened: ScrollPlayStart.Kept = .layout
        #expect(!ScrollPlayStart.usesFollowLine(kept: opened, offset: 0, isShown: true))
        #expect(ScrollPlayStart.usesFollowLine(kept: opened, offset: 497, isShown: true))
        #expect(ScrollPlayStart.leftStripTop(from: 0, to: 497))
        #expect(ScrollPlayStart.leftStripTop(from: ScrollGeometry.placeSlack, to: 497))
        // Still at the top, or never there: no change from the strip's top.
        #expect(!ScrollPlayStart.leftStripTop(from: 0, to: 0))
        #expect(!ScrollPlayStart.leftStripTop(from: 200, to: 697))
        #expect(!ScrollPlayStart.leftStripTop(from: 697, to: 200))
    }

    /// Decision 118: Stop then Play from any Play stays on the stopped sentence while the
    /// band has moved since the Stop (the bars shown or hidden, the compact player opened or
    /// closed): its first line starts inside the band, so Play's reveal of it leaves the text
    /// where it is, or (the follow line rose above it) moves the text on to it, never back,
    /// where the follow line's sentence would replay what was heard. One-line sentences, 30
    /// points apart: a band moved by 31 points puts the follow line on the next line, where
    /// the line alone skipped the stopped sentence or replayed the one before it.
    @Test func stopThenPlayInAnotherBandStaysOnTheStoppedSentence() async throws {
        let setup = one
        func holding(_ offset: Int) -> Range<Int>? {
            guard offset >= 0, offset < 1_000 else { return nil }
            return (offset / 10 * 10)..<(offset / 10 * 10 + 10)
        }
        var kept = 0
        var lineRuleMissed = 0
        var movedOn = 0
        let changes = [(hidden, bars), (bars, hidden), (compact, bars), (compact, hidden), (bars, compact), (hidden, compact)]
        for (stopBand, playBand) in changes {
            for line in 10..<90 {
                let mark = sentence(line * 10..<(line * 10 + 10))
                let stopped = TextPosition(chapterIndex: 0, utf16Offset: line * 10)
                // Following put it on the follow line of the band it stopped in.
                let offset = try #require(followOffset(mark, band: stopBand, in: setup))
                let lines = try #require(span(mark, at: offset, in: setup))
                guard abs(lines.lowerBound - FollowLine.line(in: stopBand)) <= 0.5 else { continue }
                let shown = geometry.playsStopped(mark, in: setup.strip, columns: setup.columns, offset: offset, band: playBand)
                #expect(shown, "\(stopBand) to \(playBand), line \(line)")
                let play = try #require(playPlace(offset, band: playBand, in: setup))
                let start = await ReaderPlayStart.start(play, page: nil, stopped: stopped, stoppedShown: shown) {
                    holding($0)
                }
                kept += 1
                #expect(start == stopped, "\(stopBand) to \(playBand), line \(line): \(start.utf16Offset)")
                let byLine = await ReaderPlayStart.start(play, page: nil, stopped: stopped) { holding($0) }
                if byLine != stopped { lineRuleMissed += 1 }
                // Play's reveal leaves the text where it is, or moves it on (as far as the
                // strip's end allows): never back.
                if FollowLine.needsMove(top: lines.lowerBound, bottom: lines.upperBound, in: playBand, style: .continuous) {
                    let revealed = try #require(followOffset(mark, band: playBand, in: setup))
                    #expect(revealed >= offset, "\(stopBand) to \(playBand), line \(line)")
                    if revealed > offset { movedOn += 1 }
                }
            }
        }
        #expect(kept >= 200)
        #expect(lineRuleMissed > 0)
        #expect(movedOn > 0)
    }

    /// The stopped sentence Play may start at (decision 118): its first line inside the band,
    /// wherever in it, or the text standing as near it as the strip's top allows; not above
    /// the band (the reveal would lower the text) nor below it.
    @Test func playStartsAtTheStoppedSentenceOnlyWhereItIsShown() {
        let setup = one
        func plays(_ range: Range<Int>, at offset: CGFloat, band: Range<CGFloat>) -> Bool {
            geometry.playsStopped(sentence(range), in: setup.strip, columns: setup.columns, offset: offset, band: band)
        }
        // Offset 1,000: line i's top at screen 30i - 926 (line 38 on the follow line).
        #expect(plays(380..<390, at: 1_000, band: hidden))
        #expect(plays(340..<350, at: 1_000, band: hidden))
        #expect(plays(560..<570, at: 1_000, band: hidden))
        #expect(!plays(300..<310, at: 1_000, band: hidden))
        #expect(!plays(600..<610, at: 1_000, band: hidden))
        #expect(!plays(560..<570, at: 1_000, band: compact))
        // The strip's top with the bars shown: the first line, under the top bar, is as near
        // as it can be.
        #expect(plays(0..<10, at: 0, band: bars))
    }

    /// Decision 118 at the strip's top (Scroll, Scroll (Infinite)'s first chapter, a switch
    /// from a page turn): a place in a chapter's first band opens the chapter at its top, the
    /// place anywhere on the first screen; when it is no jump's and lies below the follow
    /// line's line, Play starts on that line, so the reveal leaves the text where it is. A
    /// jump's place, and one on or above the line, stays.
    @Test func atTheStripsTopAnOpeningsPlaceBelowTheFollowLineGivesWay() throws {
        let setup = one
        // At offset 0, line 5 (strip 224) is on the follow line (217.6).
        let line = try #require(playPlace(0, band: hidden, in: setup))
        #expect(line.line == 50...59)
        #expect(line.band == nil)
        func at(_ offset: Int) -> TextPosition { TextPosition(chapterIndex: 0, utf16Offset: offset) }
        #expect(ScrollPlayStart.placeGivesWay(kept: .layout, place: at(190), line: line))
        #expect(ScrollPlayStart.placeGivesWay(kept: .layout, place: at(60), line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: .layout, place: at(59), line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: .layout, place: at(0), line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: .jump, place: at(190), line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: nil, place: at(190), line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: .layout, place: nil, line: line))
        #expect(!ScrollPlayStart.placeGivesWay(kept: .layout, place: at(190), line: ReaderPlayPlace(position: at(50))))

        func start(_ kept: ScrollPlayStart.Kept?, offset: CGFloat = 0, isShown: Bool = true, place: Int) -> ReaderPlayPlace? {
            ScrollPlayStart.playPlace(kept: kept, offset: offset, isShown: isShown, place: at(place), line: line)
        }
        // The book opened at 190, at the strip's top: the follow line's line.
        #expect(start(.layout, place: 190) == line)
        // A jump's place, one above the line, a chapter not shown yet: the place.
        #expect(start(.jump, place: 190) == ReaderPlayPlace(position: at(190)))
        #expect(start(.layout, place: 0) == ReaderPlayPlace(position: at(0)))
        #expect(start(.layout, isShown: false, place: 190) == ReaderPlayPlace(position: at(190)))
        // Off the strip's top: the follow line's, as before.
        #expect(start(.layout, offset: 500, place: 0) == line)
        #expect(start(nil, offset: 500, place: 0) == line)
        #expect(start(.jump, offset: 500, place: 0) == ReaderPlayPlace(position: at(0)))
    }

    /// The follow line's line holds no sentence start, and the sentence holding it began
    /// above the band's lines (under the top bar, or scrolled past): its reveal would lower
    /// the text, so Play starts at the next sentence, the first that starts on the screen, as
    /// the pages skip a sentence carried over from the page before; the text moves on, never
    /// back. One begun inside the band, or one with no next sentence in the band, stays.
    @Test func aSentenceBegunAboveTheBandGivesWayToTheNextOneOnTheScreen() async throws {
        let setup = one
        // Offset 1,000: line 38 (380...389) on the follow line; lines 33 to 58 start inside
        // the band.
        let play = try #require(playPlace(1_000, band: hidden, in: setup))
        #expect(play.line == 380...389)
        #expect(play.band == 330...589)
        func start(holding holder: Range<Int>, next: Range<Int>?) async -> Int {
            let found = await ReaderPlayStart.start(play, page: nil) { offset in
                if holder.contains(offset) { return holder }
                if let next, offset >= holder.upperBound, offset < next.upperBound { return next }
                return nil
            }
            return found.utf16Offset
        }
        // Begun on line 30 (above the band), running through line 38: the next one, 395.
        #expect(await start(holding: 300..<395, next: 395..<450) == 395)
        let back = try #require(followOffset(sentence(300..<395), band: hidden, in: setup))
        let on = try #require(followOffset(sentence(395..<450), band: hidden, in: setup))
        #expect(back < 1_000)
        #expect(on > 1_000)
        // Begun inside the band (line 34): that one, whose reveal leaves the text.
        #expect(await start(holding: 340..<395, next: 395..<450) == 380)
        // No next sentence in the band (or none at all): the one holding the line.
        #expect(await start(holding: 300..<600, next: 600..<650) == 380)
        #expect(await start(holding: 300..<395, next: nil) == 380)
        // At the strip's top no reveal can lower the text: no band, the holder.
        let top = try #require(playPlace(0, band: bars, in: setup))
        #expect(top.band == nil)
    }

    /// What each kind of target keeps the place as once shown (`placeAfter`): the opening's is
    /// no jump's (decision 118); a new layout before anything is shown is placed as the jump
    /// or the opening that kept the place.
    @Test func eachTargetKeepsThePlaceAsWhatShowedIt() {
        typealias Kind = ScrollReaderController.TargetKind
        #expect(Kind.opening.shown == .opening)
        #expect(Kind.jump.shown == .jump)
        #expect(Kind.layout.shown == .layout)
        #expect(Kind.chapterEnd.shown == nil)
        #expect(Kind.follow(sentence(0..<10)).shown == nil)
        #expect(Kind.relayout(keptJump: false, isShowingText: false) == .opening)
        #expect(Kind.relayout(keptJump: true, isShowingText: false) == .jump)
        #expect(Kind.relayout(keptJump: false, isShowingText: true) == .layout)
        #expect(Kind.relayout(keptJump: true, isShowingText: true) == .layout)
        // An opening's place laid out again stays no jump's.
        #expect(!ScrollPlayStart.keptJump(after: Kind.layout.shown!, keptJumpBefore: ScrollPlayStart.keptJump(
            after: Kind.opening.shown!, keptJumpBefore: nil)))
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
        #expect(geometry.followOffset(for: sentence(chapter: 1, 0..<0), in: strip, columns: columns, band: hidden) == top)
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

    // MARK: - A chapter's range (the scrubber) and its start (the status bar's tap)

    /// Chapter 0 alone: from its top (the first line at the band's top) to its last line at
    /// the band's bottom, which is the strip's end.
    @Test func aSingleChaptersRangeIsTheWholeStrip() throws {
        let setup = one
        let range = try #require(geometry.chapterRange(of: 0, in: setup.strip, columns: setup.columns))
        #expect(range == 0...CGFloat(3_130 - 874))
        #expect(!ScrollGeometry.fits(range))
        #expect(geometry.chapterRange(of: 1, in: setup.strip, columns: setup.columns) == nil)
    }

    /// A chapter between others: its first line at the band's top (its lead above it), its
    /// last line at the band's bottom (its tail below), whatever is joined around it.
    @Test func aMiddleChaptersRangeIsItsOwnLines() throws {
        let setup = two
        let first = try #require(geometry.chapterRange(of: 0, in: setup.strip, columns: setup.columns))
        #expect(first == 0...2_256)
        let second = try #require(geometry.chapterRange(of: 1, in: setup.strip, columns: setup.columns))
        let block = try #require(setup.strip.block(chapter: 1))
        #expect(second.lowerBound == block.top)
        #expect(second.lowerBound == block.stripY(0) - geometry.band.minY)
        #expect(second.upperBound == block.stripY(setup.columns[1]!.bottom) - geometry.band.maxY)
        // The last line is at the band's bottom there.
        #expect(block.stripY(setup.columns[1]!.bottom) - second.upperBound == geometry.band.maxY)
    }

    /// A TXT part joined above and below has the same range, relative to its column, as the
    /// chapter alone: seams never change it. Joined above, its range starts with the part
    /// above's last lines showing above its first.
    @Test func aJoinedPartsRangeIsTheSameAsUnjoined() throws {
        let column = column(lines: 100)
        var joined = ScrollStrip()
        joined.reset(chapter: 0, geometry.extent(of: column, joinedBelow: true))
        joined.append(chapter: 1, geometry.extent(of: column, joinedAbove: true, joinedBelow: true))
        joined.append(chapter: 2, geometry.extent(of: column, joinedAbove: true))
        let columns = [0: column, 1: column, 2: column]
        let setup = two
        for chapter in [0, 1] {
            let joinedBlock = try #require(joined.block(chapter: chapter))
            let alone = try #require(setup.strip.block(chapter: chapter))
            let joinedRange = try #require(geometry.chapterRange(of: chapter, in: joined, columns: columns))
            let aloneRange = try #require(geometry.chapterRange(of: chapter, in: setup.strip, columns: setup.columns))
            #expect(joinedRange.lowerBound - joinedBlock.origin == aloneRange.lowerBound - alone.origin, "chapter \(chapter)")
            #expect(joinedRange.upperBound - joinedBlock.origin == aloneRange.upperBound - alone.origin, "chapter \(chapter)")
        }
        // Part 1's range begins above its block's top: the part above shows over its first line.
        let middle = try #require(joined.block(chapter: 1))
        let range = try #require(geometry.chapterRange(of: 1, in: joined, columns: columns))
        #expect(range.lowerBound < middle.top)
    }

    /// A chapter no taller than the band has a range of no length (the scrubber shows "100%").
    @Test func aChapterShorterThanTheScreenFits() throws {
        let short = column(lines: 10)
        var alone = ScrollStrip()
        alone.reset(chapter: 0, extent(short))
        let range = try #require(geometry.chapterRange(of: 0, in: alone, columns: [0: short]))
        #expect(ScrollGeometry.fits(range))
        #expect(geometry.fraction(of: 0, in: range) == 0)
        // Between two long chapters too.
        let long = column(lines: 100)
        var middle = ScrollStrip()
        middle.reset(chapter: 0, extent(long))
        middle.append(chapter: 1, extent(short))
        middle.append(chapter: 2, extent(long))
        let between = try #require(geometry.chapterRange(of: 1, in: middle, columns: [0: long, 1: short, 2: long]))
        #expect(ScrollGeometry.fits(between))
        #expect(between.lowerBound == middle.block(chapter: 1)!.top)
    }

    /// The offset a scrub began at is in the range: a reading top in the chapter's lead or
    /// in the previous chapter's tail (where the place is already this chapter's start), or
    /// below where the last line reaches the band's bottom.
    @Test func theHoldOffsetIsIncluded() throws {
        let setup = two
        // Strip 3,092 is in chapter 0's tail: the place is chapter 1's start.
        #expect(place(3_030, in: setup) == TextPosition(chapterIndex: 1, utf16Offset: 0))
        let held = try #require(geometry.chapterRange(of: 1, in: setup.strip, columns: setup.columns, including: 3_030))
        #expect(held.lowerBound == 3_030)
        #expect(geometry.fraction(of: 3_030, in: held) == 0)
        let below = try #require(geometry.chapterRange(of: 0, in: setup.strip, columns: setup.columns, including: 2_300))
        #expect(below == 0...2_300)
        #expect(geometry.fraction(of: 2_300, in: below) == 1)
        // Inside the range it changes nothing.
        #expect(geometry.chapterRange(of: 0, in: setup.strip, columns: setup.columns, including: 1_000) == 0...2_256)
    }

    /// Exact, not whole points (requests-5 decision 44): a thousandth of the range is a
    /// thousandth of its length.
    @Test func offsetsAndFractionsRoundTripExactly() throws {
        let setup = two
        for chapter in [0, 1] {
            let range = try #require(geometry.chapterRange(of: chapter, in: setup.strip, columns: setup.columns))
            for offset in stride(from: range.lowerBound, through: range.upperBound, by: 37.3) {
                let fraction = geometry.fraction(of: offset, in: range)
                #expect(abs(geometry.offset(atFraction: fraction, in: range) - offset) < 1e-6)
            }
            #expect(geometry.offset(atFraction: 0, in: range) == range.lowerBound)
            #expect(geometry.offset(atFraction: 1, in: range) == range.upperBound)
            #expect(geometry.offset(atFraction: -3, in: range) == range.lowerBound)
            #expect(geometry.offset(atFraction: 4, in: range) == range.upperBound)
            let length = range.upperBound - range.lowerBound
            let step = geometry.offset(atFraction: 0.501, in: range) - geometry.offset(atFraction: 0.5, in: range)
            #expect(abs(step - length / 1000) < 1e-6)
        }
        #expect(geometry.fraction(of: -50, in: 0...2_256) == 0)
        #expect(geometry.fraction(of: 9_000, in: 0...2_256) == 1)
    }

    /// The status bar's tap: deep in a chapter it goes up to the chapter's first line at the
    /// band's top; with the reading top in the chapter's lead, or in the previous chapter's
    /// tail where the place is this chapter already, the start is at or below it, so nothing
    /// moves (never down, never to the previous chapter).
    @Test func theChapterStartIsAboveOrNothingMoves() throws {
        let setup = two
        let start = try #require(geometry.chapterStartTarget(of: 1, in: setup.strip, columns: setup.columns))
        let block = try #require(setup.strip.block(chapter: 1))
        #expect(start == block.top)
        #expect(block.stripY(0) - start == geometry.band.minY)
        // Deep in chapter 1.
        #expect(place(4_000, in: setup)?.chapterIndex == 1)
        #expect(start < 4_000 - 0.5)
        // The reading top in chapter 1's lead, and in chapter 0's tail: no move.
        for offset: CGFloat in [3_100, 3_068, 3_030, start] {
            #expect(place(offset, in: setup)?.chapterIndex == 1, "offset \(offset)")
            #expect(start >= offset - 0.5, "offset \(offset)")
        }
        // Never chapter 0: its own start is the strip's top.
        #expect(start > geometry.chapterStartTarget(of: 0, in: setup.strip, columns: setup.columns)!)
        #expect(geometry.chapterStartTarget(of: 0, in: setup.strip, columns: setup.columns) == 0)
    }

    /// A column laid out around an anchor, not reaching its chapter's start yet: no target
    /// (the reader jumps to the chapter's start instead).
    @Test func aColumnNotReachingItsStartHasNoTarget() {
        let lines = (0..<50).map { index in
            let top = CGFloat(index) * 30
            return ColumnLine(range: (1_000 + index * 10)..<(1_010 + index * 10), top: top, bottom: top + 24, baseline: top + 19)
        }
        let partial = ChapterColumn(lines: lines, chapterLength: 3_000, lineSpacing: 6, paragraphGap: 20)
        #expect(!partial.reachesStart)
        var strip = ScrollStrip()
        strip.reset(chapter: 4, geometry.extent(of: partial))
        #expect(geometry.chapterStartTarget(of: 4, in: strip, columns: [4: partial]) == nil)
        #expect(geometry.chapterRange(of: 4, in: strip, columns: [4: partial]) != nil)
    }

    @Test func offsetsAreClampedToTheStrip() {
        let setup = one
        #expect(geometry.clamped(-20, in: setup.strip) == 0)
        #expect(geometry.clamped(5_000, in: setup.strip) == CGFloat(3_130 - 874))
        #expect(geometry.clamped(1_000, in: setup.strip) == 1_000)
    }
}

extension ScrollGeometryTests {
    @Test func detectedSectionScrubsBetweenItsOwnFirstAndLastLines() throws {
        let setup = one
        let section = try #require(geometry.chapterRange(
            of: 0, in: setup.strip, columns: setup.columns, section: 200..<700))
        let full = try #require(geometry.chapterRange(of: 0, in: setup.strip, columns: setup.columns))
        #expect(section.lowerBound == full.lowerBound + 20 * 30)
        #expect(section.upperBound == full.upperBound - 30 * 30)
        let short = try #require(geometry.chapterRange(
            of: 0, in: setup.strip, columns: setup.columns, section: 200..<210))
        #expect(ScrollGeometry.fits(short))
    }
}
