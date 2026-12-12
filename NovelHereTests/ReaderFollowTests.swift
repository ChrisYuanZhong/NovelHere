import QuartzCore
import Testing
import UIKit
@testable import NovelHere

/// requests-10 decision 64: read-along (`ReadAlong`, `FollowLine`) replaces decision 48's
/// test; the second after a touch stays a hold (`SurfaceTouch`). Also what counts as on
/// screen (decisions 47, 54): the readable band, which ends at the reader's player sheet while
/// it covers part of the text (`SheetCover`), and the lines of the page shown inside it.
struct ReaderFollowTests {
    // MARK: - The quiet second

    /// The second after a lift, a fling's end or a turn's end is a hold; an earlier time
    /// never moves the last touch back.
    @Test func theSecondAfterATouchIsAHold() {
        var touch = SurfaceTouch()
        touch.began(count: 1, at: 98.8)
        touch.ended(count: 1, at: 99)
        #expect(!touch.isQuiet(at: 99.5))
        #expect(touch.isQuiet(at: 100))
        touch.noteActivity(at: 99.5)
        #expect(!touch.isQuiet(at: 100.4))
        #expect(touch.isQuiet(at: 100.5))
        touch.noteActivity(at: 20)
        #expect(!touch.isQuiet(at: 100.4))
        #expect(touch.lastActivity == 99.5)
        #expect(AutoFollow.quietSeconds == 1)
        // A finger resting holds however long it rests; a scrub holds while it lasts.
        var finger = SurfaceTouch()
        finger.began(count: 1, at: 10)
        #expect(!finger.isQuiet(at: 100))
        var scrub = SurfaceTouch()
        scrub.beginHold(at: 10)
        #expect(!scrub.isQuiet(at: 50))
        scrub.endHold(at: 50)
        #expect(!scrub.isQuiet(at: 50.9))
        #expect(scrub.isQuiet(at: 51))
    }

    // MARK: - The fingers

    @Test func fingersAreCountedAcrossMultiTouchAndCancel() {
        var touch = SurfaceTouch()
        touch.began(count: 1, at: 1)
        touch.began(count: 2, at: 2)
        #expect(touch.fingersDown == 3)
        touch.ended(count: 1, at: 3)
        #expect(touch.fingersDown == 2)
        #expect(!touch.isQuiet(at: 10))
        // Canceled by the system: reported as lifted.
        touch.ended(count: 2, at: 4)
        #expect(touch.fingersDown == 0)
        #expect(!touch.isQuiet(at: 4.99))
        #expect(touch.isQuiet(at: 5))
        // Never below none.
        touch.ended(count: 3, at: 6)
        #expect(touch.fingersDown == 0)
        #expect(touch.lastActivity == 6)
    }

    /// A new surface (another page turn) drops the fingers counted on the old one, but not
    /// when they were last seen.
    @Test func aNewSurfaceDropsTheFingersOfTheOldOne() {
        var touch = SurfaceTouch()
        touch.began(count: 1, at: 5)
        touch.surfaceChanged()
        #expect(touch.fingersDown == 0)
        #expect(!touch.isQuiet(at: 5.5))
        #expect(touch.isQuiet(at: 6))
    }

    @Test func holdsNestAndNeverGoBelowNone() {
        var touch = SurfaceTouch()
        touch.beginHold(at: 1)
        touch.beginHold(at: 1)
        touch.endHold(at: 2)
        #expect(touch.holds == 1)
        #expect(!touch.isQuiet(at: 10))
        touch.endHold(at: 2)
        touch.endHold(at: 2)
        #expect(touch.holds == 0)
        #expect(touch.isQuiet(at: 3))
    }

    // MARK: - The readable band (decision 54)

    /// On an iPhone 18 Pro in portrait: 874 points tall, the island's 62 above and the home
    /// indicator's 34 below.
    private let windowInsets = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)

    @Test func theBarsHiddenLeaveTheSafeArea() {
        let band = ReadableBand.of(height: 874, viewInsets: windowInsets, windowInsets: windowInsets, bottomBarInset: 0)
        #expect(band == 62..<840)
    }

    /// The surface's own safe area takes in the top bar while it shows; the bottom bar
    /// floats over the surface and comes from the chrome.
    @Test func theBarsShownAreTakenOut() {
        let shown = UIEdgeInsets(top: 116, left: 0, bottom: 34, right: 0)
        let band = ReadableBand.of(height: 874, viewInsets: shown, windowInsets: windowInsets, bottomBarInset: 96)
        #expect(band == 116..<778)
        // Never above the island or below the home indicator, whatever the view reports.
        let none = ReadableBand.of(height: 874, viewInsets: .zero, windowInsets: windowInsets, bottomBarInset: 0)
        #expect(none == 62..<840)
        // A screen all covered: empty, at its top.
        let covered = ReadableBand.of(height: 100, viewInsets: windowInsets, windowInsets: windowInsets, bottomBarInset: 60)
        #expect(covered == 62..<62)
    }

    // MARK: - On the page shown (paged turns)

    private func line(_ range: Range<Int>, top: CGFloat) -> (range: Range<Int>, rect: CGRect) {
        (range, CGRect(x: 20, y: top, width: 362, height: 24))
    }

    private func readable(
        _ sentence: Range<Int>, on lines: [(range: Range<Int>, rect: CGRect)], page: Range<Int>, holdsStart: Bool,
        band: Range<CGFloat> = 62..<840
    ) -> Bool {
        PageVisibility.isReadable(sentence, lines: lines, pageRange: page, holdsStart: holdsStart, readable: band)
    }

    /// A sentence that starts on one page and runs on to the next is on both.
    @Test func aSentenceAcrossTwoPagesIsOnBoth() {
        let sentence = 950..<1_080
        let first = [line(900..<950, top: 700), line(950..<1_000, top: 730)]
        let second = [line(1_000..<1_050, top: 74), line(1_050..<1_100, top: 104)]
        #expect(readable(sentence, on: first, page: 0..<1_000, holdsStart: true))
        #expect(readable(sentence, on: second, page: 1_000..<2_000, holdsStart: false))
        // The pages before and after.
        #expect(!readable(sentence, on: [line(2_000..<2_050, top: 74)], page: 2_000..<3_000, holdsStart: false))
        #expect(!readable(sentence, on: [line(900..<950, top: 700)], page: 0..<950, holdsStart: false))
    }

    /// With the bars shown, a sentence whose lines on the page lie only behind the top bar
    /// or the bottom bar is off screen; one line in between is enough.
    @Test func aSentenceOnlyBehindTheBarsIsOffScreen() {
        let bars: Range<CGFloat> = 116..<778
        let top = [line(0..<40, top: 74), line(40..<80, top: 104)]
        let bottom = [line(500..<540, top: 784), line(540..<580, top: 814)]
        #expect(readable(0..<30, on: top, page: 0..<600, holdsStart: true))
        #expect(!readable(0..<30, on: top, page: 0..<600, holdsStart: true, band: bars))
        // Its second line comes out below the top bar (104 to 128).
        #expect(readable(0..<60, on: top, page: 0..<600, holdsStart: true, band: bars))
        #expect(readable(520..<580, on: bottom, page: 0..<600, holdsStart: true))
        #expect(!readable(520..<580, on: bottom, page: 0..<600, holdsStart: true, band: bars))
    }

    /// An empty sentence at a chapter's very end holds no line: the page that holds it
    /// (its last, `holdsStart`) is enough.
    @Test func aSentenceAtTheChaptersEndIsOnItsLastPage() {
        let lines = [line(1_960..<2_000, top: 700)]
        #expect(readable(2_000..<2_000, on: lines, page: 1_000..<2_000, holdsStart: true))
        #expect(!readable(2_000..<2_000, on: lines, page: 1_000..<2_000, holdsStart: false))
    }
}

/// requests-10: the reader's player sheet ends the readable band at its top while it covers
/// the lower part of the text: on an iPhone 18 Pro in portrait (402 × 874), with the bars
/// shown (116..<778).
struct SheetCoverTests {
    private let size = CGSize(width: 402, height: 874)
    private let bars: Range<CGFloat> = 116..<778
    private let windowInsets = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
    private let shownInsets = UIEdgeInsets(top: 116, left: 0, bottom: 34, right: 0)

    /// The floating compact sheet (drawn at 0.96, 8 points in), its visible part ending
    /// above the home indicator's band.
    private func floating(top: CGFloat, bottom: CGFloat = 833.3) -> CGRect {
        CGRect(x: 8, y: top, width: 386, height: bottom - top)
    }

    @Test func theFloatingCompactSheetCounts() throws {
        let top = try #require(SheetCover.top(of: CGRect(x: 8, y: 578.9, width: 386, height: 254.4), in: size, over: bars))
        #expect(top == 578.9)
        let shown = ReadableBand.of(
            height: 874, viewInsets: shownInsets, windowInsets: windowInsets, bottomBarInset: 96, sheetTop: top)
        #expect(shown == 116..<578.9)
        let hidden = ReadableBand.of(
            height: 874, viewInsets: windowInsets, windowInsets: windowInsets, bottomBarInset: 0, sheetTop: top)
        #expect(hidden == 62..<578.9)
    }

    @Test func noSheetOrTheLargeSheetIsIgnored() {
        #expect(SheetCover.top(of: nil, in: size, over: bars) == nil)
        #expect(SheetCover.top(of: CGRect(x: 0, y: 62, width: 402, height: 778), in: size, over: bars) == nil)
    }

    /// A sheet counts while it leaves at least 30% of the band above it: 116 + 0.3 × 662.
    @Test func theThirtyPercentBoundary() {
        #expect(SheetCover.top(of: floating(top: 314.6), in: size, over: bars) == 314.6)
        #expect(SheetCover.top(of: floating(top: 314), in: size, over: bars) == nil)
    }

    /// Not reaching down to within 64 points of the screen's bottom: not a bottom sheet.
    @Test func aSheetThatIsNotAtTheBottomIsIgnored() {
        #expect(SheetCover.top(of: floating(top: 580, bottom: 800), in: size, over: bars) == nil)
        #expect(SheetCover.top(of: floating(top: 580, bottom: 810), in: size, over: bars) == 580)
    }

    /// An iPad's form sheet, centered and narrower than 85% of the screen.
    @Test func anIPadFormSheetIsIgnored() {
        let pad = CGSize(width: 1_024, height: 1_366)
        #expect(SheetCover.top(of: CGRect(x: 242, y: 373, width: 540, height: 620), in: pad, over: 24..<1_346) == nil)
        // As wide, but not at the bottom either way.
        #expect(SheetCover.top(of: CGRect(x: 242, y: 900, width: 540, height: 446), in: pad, over: 24..<1_346) == nil)
    }

    /// A sheet whose top is below the band's bottom changes nothing.
    @Test func aSheetTopBelowTheBandChangesNothing() {
        let top = SheetCover.top(of: floating(top: 800, bottom: 840), in: size, over: bars)
        #expect(top == 800)
        let band = ReadableBand.of(
            height: 874, viewInsets: shownInsets, windowInsets: windowInsets, bottomBarInset: 96, sheetTop: top)
        #expect(band == bars)
    }
}

/// reader-ui-2: in the pages, auto-follow leaves a jump that waits for its page alone (a
/// bookmark or search hit deep in a long chapter, laid out from its start): following would
/// throw it away. The menu stops it too; explicit reveals do not ask.
struct PagedFollowTests {
    @Test func aJumpWaitingForItsPageIsLeftAlone() {
        #expect(PagedFollow.allows(isMenuUp: false, isAwaitingPage: false))
        #expect(!PagedFollow.allows(isMenuUp: false, isAwaitingPage: true))
        #expect(!PagedFollow.allows(isMenuUp: true, isAwaitingPage: false))
    }

    @Test func onlyAutoFollowIsNotExplicit() {
        #expect(!Reveal.follow.isExplicit)
        #expect(Reveal.explicit.isExplicit)
    }
}

/// Decision 118: an explicit reveal (Play, Read from Here, the headphones, Back to Listening
/// Position) stays on a page the sentence fills from the page before, so Play on a page no
/// sentence starts on reads its top line's sentence and turns no page back; a sentence that
/// only runs onto the page, another starting on it, is turned back to (decision 69), and
/// read-along's following always turns to where the sentence starts (`PageReveal`).
struct PageRevealTests {
    @Test func aPageTheSentenceFillsFromThePageBeforeIsInPlaceForAnExplicitReveal() {
        let page = 1_000..<1_400
        // Begun on the page before and filling this one: an explicit reveal keeps the page,
        // following turns back to the sentence's start.
        for sentence in [900..<1_500, 950..<1_400, 999..<1_001] {
            #expect(PageReveal.keepsPage(
                sentence: sentence, page: page, holdsStart: false, isExplicit: true, fillsPage: true), "\(sentence)")
            #expect(!PageReveal.keepsPage(
                sentence: sentence, page: page, holdsStart: false, isExplicit: false, fillsPage: true), "\(sentence)")
        }
        // Starting on the page: kept either way.
        #expect(PageReveal.keepsPage(sentence: 1_100..<1_200, page: page, holdsStart: true, isExplicit: false, fillsPage: false))
        #expect(PageReveal.keepsPage(sentence: 1_000..<1_200, page: page, holdsStart: true, isExplicit: true, fillsPage: false))
        // Begun and ended on pages before, or on a page after: turned to.
        #expect(!PageReveal.keepsPage(sentence: 800..<1_000, page: page, holdsStart: false, isExplicit: true, fillsPage: true))
        #expect(!PageReveal.keepsPage(sentence: 1_400..<1_500, page: page, holdsStart: false, isExplicit: true, fillsPage: true))
    }

    /// The verifier's iPad case (Slide): a listening sentence 233..<256 begun on page 1 and
    /// running onto page 2 (237..<523), where the next sentence starts. Play (a resume), Read
    /// from Here, the headphones and Back to Listening Position turn back to page 1, where it
    /// starts, as before decision 118, and Back to Listening Position shows on page 2.
    @Test func aSentenceThatOnlyRunsOntoThePageIsTurnedBackTo() {
        #expect(!PageReveal.keepsPage(sentence: 233..<256, page: 237..<523, holdsStart: false, isExplicit: true, fillsPage: false))
        #expect(!PageReveal.keepsPage(sentence: 233..<256, page: 237..<523, holdsStart: false, isExplicit: false, fillsPage: false))
    }

    /// Whether anything listening reads follows the sentence on the page: spaces, line breaks
    /// (a paragraph's "\n" ends a page) and a picture's placeholder are not read.
    @Test func onlyBlanksAndPicturesAfterTheSentenceFillThePage() {
        let text = "Begun before. Ends here.\n\u{3000}\u{FFFC} \nNext one." as NSString
        // "Ends here." runs to 24; then "\n", the ideographic space, the picture, " ", "\n" (to 29).
        #expect(PageReveal.fillsPage(text, from: 24, to: 29))
        #expect(!PageReveal.fillsPage(text, from: 24, to: 30))
        #expect(!PageReveal.fillsPage(text, from: 13, to: 29))
        // Running past the page: nothing of the page follows it.
        #expect(PageReveal.fillsPage(text, from: 40, to: 29))
        #expect(PageReveal.fillsPage(text, from: 24, to: 1_000) == false)
    }
}
