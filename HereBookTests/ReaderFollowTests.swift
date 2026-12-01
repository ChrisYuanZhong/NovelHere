import QuartzCore
import Testing
import UIKit
@testable import HereBook

/// requests-6 decision 48: auto-follow moves the text at a sentence transition only when the
/// sentence highlighted until then is on screen and the reading surface was left alone for a
/// second; Play, Read from Here and Back to Listening Position move it whatever the touch.
/// Also what counts as on screen (decisions 47, 54): the readable band, and the lines of the
/// page shown inside it.
struct ReaderFollowTests {
    private let first = ListeningMark(chapterIndex: 3, utf16Range: 100..<140, isActive: true)
    private let second = ListeningMark(chapterIndex: 3, utf16Range: 140..<190, isActive: true)

    /// A surface last touched (a lift) at `lifted`.
    private func touched(at lifted: CFTimeInterval) -> SurfaceTouch {
        var touch = SurfaceTouch()
        touch.began(count: 1, at: lifted - 0.2)
        touch.ended(count: 1, at: lifted)
        return touch
    }

    private func move(
        from previous: ListeningMark? = nil, to mark: ListeningMark, onScreen: Bool = true, menuIsUp: Bool = false,
        touch: SurfaceTouch = SurfaceTouch(), now: CFTimeInterval = 100
    ) -> AutoFollow.Move? {
        AutoFollow.move(
            from: previous ?? first, to: mark, previousOnScreen: onScreen, menuIsUp: menuIsUp, touch: touch, now: now)
    }

    // MARK: - The transition

    @Test func followsWhenTheSentenceWasOnScreenAndTheSurfaceWasLeftAloneASecond() {
        #expect(move(to: second, touch: touched(at: 99)) == .follow)
        // Never touched since the reader opened.
        #expect(move(to: second) == .follow)
        #expect(AutoFollow.quietSeconds == 1)
    }

    @Test func aTouchUnderASecondAgoSkipsTheTransition() {
        #expect(move(to: second, touch: touched(at: 99.01)) == nil)
        #expect(move(to: second, touch: touched(at: 100)) == nil)
    }

    @Test func aFingerOnTheSurfaceSkipsTheTransitionHoweverLongItRests() {
        var touch = SurfaceTouch()
        touch.began(count: 1, at: 10)
        #expect(move(to: second, touch: touch, now: 100) == nil)
        touch.ended(count: 1, at: 100)
        #expect(move(to: second, touch: touch, now: 100.5) == nil)
        #expect(move(to: second, touch: touch, now: 101) == .follow)
    }

    /// A scrub holds the text without a finger on the surface; its end counts as a touch.
    @Test func aScrubSkipsTheTransitionWhileItLastsAndForASecondAfter() {
        var touch = SurfaceTouch()
        touch.beginHold(at: 10)
        #expect(move(to: second, touch: touch, now: 50) == nil)
        touch.endHold(at: 50)
        #expect(move(to: second, touch: touch, now: 50.9) == nil)
        #expect(move(to: second, touch: touch, now: 51) == .follow)
    }

    /// The end of a fling's momentum or of a finger's page turn, a drag, a jump: a touch now.
    @Test func theEndOfMomentumCountsAsATouch() {
        var touch = touched(at: 10)
        touch.noteActivity(at: 99.5)
        #expect(move(to: second, touch: touch, now: 100) == nil)
        #expect(move(to: second, touch: touch, now: 100.5) == .follow)
        // An earlier time never moves the last touch back.
        touch.noteActivity(at: 20)
        #expect(move(to: second, touch: touch, now: 100.4) == nil)
    }

    @Test func theSentenceMenuSkipsTheTransition() {
        #expect(move(to: second, menuIsUp: true) == nil)
    }

    /// The sentence highlighted until now is off screen: the text stays, and nothing is owed.
    @Test func aSentenceOffScreenIsNotFollowed() {
        #expect(move(to: second, onScreen: false) == nil)
        #expect(!AutoFollow.follows(previousOnScreen: false, menuIsUp: false, touch: SurfaceTouch(), now: 100))
        #expect(AutoFollow.follows(previousOnScreen: true, menuIsUp: false, touch: SurfaceTouch(), now: 100))
    }

    /// Playback starting, from any control, brings the sentence into view: an explicit
    /// reveal, whatever the touch, the menu or what is on screen.
    @Test func playbackStartingRevealsWhateverTheTouch() {
        var touch = SurfaceTouch()
        touch.began(count: 2, at: 99.9)
        #expect(move(from: first.paused, to: second, onScreen: false, menuIsUp: true, touch: touch) == .reveal)
        #expect(
            AutoFollow.move(from: nil, to: first, previousOnScreen: false, menuIsUp: false, touch: touch, now: 100) == .reveal)
    }

    /// Pausing, a paused sentence moving (a skip in the player), and the same sentence again
    /// leave the text where it is.
    @Test func nothingMovesForAPauseOrAPausedSentence() {
        #expect(move(from: first, to: first.paused) == nil)
        #expect(move(from: first.paused, to: second.paused) == nil)
        #expect(move(from: first, to: first) == nil)
    }

    /// Into the next chapter: the same rule.
    @Test func theNextChapterFollowsByTheSameRule() {
        let next = ListeningMark(chapterIndex: 4, utf16Range: 0..<30, isActive: true)
        #expect(move(from: second, to: next) == .follow)
        #expect(move(from: second, to: next, onScreen: false) == nil)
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
        #expect(Reveal.back.isExplicit)
    }
}
