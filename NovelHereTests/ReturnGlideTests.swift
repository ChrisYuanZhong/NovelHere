import CoreGraphics
import CoreModel
import Testing
@testable import NovelHere

/// requests-7 decision 58: Back to Listening Position always animates to the sentence in the
/// same time however far it is, ease-in-out; from farther than the glide's reach, or from a
/// chapter not laid out where the text is, the text is first set a screen short of the
/// sentence on the side it comes from, and that last screen is animated.
struct ReturnGlideTests {
    private let screen: CGFloat = 874

    @Test func theTimeIsTheSameWhateverTheDistance() {
        for distance: CGFloat in [40, 800, 1_700] {
            let glide = ReturnGlide(from: 1_000, to: 1_000 + distance, start: 10)
            #expect(!glide.isFinished(at: 10 + ReturnGlide.duration - 0.001))
            #expect(glide.isFinished(at: 10 + ReturnGlide.duration))
            #expect(glide.offset(at: 10 + ReturnGlide.duration) == 1_000 + distance)
        }
        #expect(ReturnGlide.duration == 0.35)
    }

    @Test func itEasesInAndOut() {
        let glide = ReturnGlide(from: 0, to: 1_000, start: 0)
        let duration = ReturnGlide.duration
        #expect(glide.offset(at: -1) == 0)
        #expect(abs(glide.offset(at: duration / 2) - 500) < 0.5)
        // Slow at both ends, faster in the middle than a linear move.
        #expect(glide.offset(at: duration * 0.1) < 100)
        #expect(glide.offset(at: duration * 0.9) > 900)
        let steps = (0...10).map { glide.offset(at: duration * Double($0) / 10) }
        #expect(zip(steps.dropFirst(), steps).allSatisfy { $0 >= $1 })
        #expect(glide.offset(at: duration * 2) == 1_000)
    }

    @Test func aReturnWithinReachIsAnimatedAllTheWay() {
        #expect(ReturnGlide.startOffset(from: 5_000, to: 5_300, screen: screen) == 5_000)
        #expect(ReturnGlide.startOffset(from: 5_000, to: 5_000 + 2 * screen, screen: screen) == 5_000)
        #expect(ReturnGlide.startOffset(from: 5_000, to: 5_000 - 2 * screen, screen: screen) == 5_000)
    }

    @Test func aFartherReturnStartsAScreenShortOnTheSideItComesFrom() {
        // Down the book: from above the sentence.
        #expect(ReturnGlide.startOffset(from: 1_000, to: 20_000, screen: screen) == 20_000 - screen)
        // Up the book: from below it.
        #expect(ReturnGlide.startOffset(from: 20_000, to: 1_000, screen: screen) == 1_000 + screen)
        #expect(ReturnGlide.reachScreens == 2)
        #expect(ReturnGlide.leadScreens == 1)
    }

    @Test func aReturnFromAnotherChapterStartsAScreenShortInItsTravel() {
        #expect(ReturnGlide.startOffset(to: 3_000, travel: .down, screen: screen) == 3_000 - screen)
        #expect(ReturnGlide.startOffset(to: 3_000, travel: .up, screen: screen) == 3_000 + screen)
        let strip: ClosedRange<CGFloat> = 0...10_000
        #expect(ReturnGlide.startOffset(to: 3_000, travel: .down, screen: screen, within: strip) == 3_000 - screen)
        #expect(ReturnGlide.startOffset(to: 3_000, travel: .up, screen: screen, within: strip) == 3_000 + screen)
    }

    /// The strip may leave less than a screen on the side the text comes from: the glide is
    /// shorter, but never nothing.
    @Test func aChaptersEdgeShortensTheGlideOrTurnsItAround() {
        let strip: ClosedRange<CGFloat> = 0...10_000
        // Some room above a chapter's early sentence: from the strip's top.
        #expect(ReturnGlide.startOffset(to: 400, travel: .down, screen: screen, within: strip) == 0)
        // Next to none (a chapter's first lines, nothing joined above): from below instead.
        #expect(ReturnGlide.startOffset(to: 100, travel: .down, screen: screen, within: strip) == 100 + screen)
        #expect(ReturnGlide.startOffset(to: 0, travel: .down, screen: screen, within: strip) == screen)
        // The same at the strip's end, moving up the book.
        #expect(ReturnGlide.startOffset(to: 9_950, travel: .up, screen: screen, within: strip) == 9_950 - screen)
    }
}

/// reader-ui-1: a chapter of the scrolling reader that failed to read is not read again by the
/// window's own joins and warms, but a target in it (a jump, a reveal) reads it again, so the
/// target never waits with nothing on screen.
/// Decision 69 (C7, C11, C20): how every reveal moves the text, one pure decision.
struct RevealPlanTests {
    private let sentence = TextPosition(chapterIndex: 3, utf16Offset: 40)
    private let band: CGFloat = 700

    private func scroll(
        _ kind: Reveal, distance: CGFloat?, glidingTo: TextPosition? = nil, canAnimate: Bool = true
    ) -> RevealPlan {
        RevealPlan.scroll(
            kind: kind, sentence: sentence, distance: distance, bandHeight: band, glidingTo: glidingTo,
            canAnimate: canAnimate)
    }

    @Test func everyExplicitRevealGlides() {
        #expect(scroll(.explicit, distance: 874) == .glide)
        #expect(scroll(.explicit, distance: -5 * 874) == .glide)
        #expect(scroll(.explicit, distance: nil) == .glide)
    }

    /// The second reveal of one Play leaves the glide alone; another sentence glides anew.
    @Test func aSecondRevealOfTheSentenceGlidedToIsNone() {
        #expect(scroll(.explicit, distance: 300, glidingTo: sentence) == .none)
        #expect(scroll(.explicit, distance: nil, glidingTo: sentence) == .none)
        #expect(scroll(.explicit, distance: 300, glidingTo: TextPosition(chapterIndex: 3, utf16Offset: 90)) == .glide)
    }

    @Test func withoutAnimationEveryMoveIsAtOnce() {
        #expect(scroll(.explicit, distance: 874, canAnimate: false) == .atOnce)
        #expect(scroll(.explicit, distance: nil, canAnimate: false) == .atOnce)
        #expect(scroll(.follow, distance: 100, canAnimate: false) == .atOnce)
    }

    @Test func underHalfAPointNothingMoves() {
        #expect(scroll(.explicit, distance: 0.3) == .none)
        #expect(scroll(.follow, distance: -0.4) == .none)
    }

    /// Read-along keeps decision 64's moves: animated under a band and a half, else at once.
    @Test func followingIsAnimatedOnlyWhenShort() {
        #expect(scroll(.follow, distance: 1.4 * band) == .animated)
        #expect(scroll(.follow, distance: 1.6 * band) == .atOnce)
        #expect(scroll(.follow, distance: nil) == .atOnce)
        #expect(scroll(.follow, distance: 100, glidingTo: sentence) == .animated)
    }

    @Test func thePagesTurnOnceForAnExplicitReveal() {
        #expect(RevealPlan.pageTurnAnimated(kind: .explicit, isShowingPage: true, isNeighbor: false, canAnimate: true))
        // The book opening: nothing shown yet.
        #expect(!RevealPlan.pageTurnAnimated(kind: .explicit, isShowingPage: false, isNeighbor: false, canAnimate: true))
        #expect(!RevealPlan.pageTurnAnimated(kind: .follow, isShowingPage: true, isNeighbor: false, canAnimate: true))
        #expect(RevealPlan.pageTurnAnimated(kind: .follow, isShowingPage: true, isNeighbor: true, canAnimate: true))
        // The app not in front.
        #expect(!RevealPlan.pageTurnAnimated(kind: .explicit, isShowingPage: true, isNeighbor: true, canAnimate: false))
    }
}

struct FailedChaptersTests {
    @Test func theWindowLeavesAFailedChapterAlone() {
        var failed = FailedChapters()
        #expect(!failed.refuses(12))
        failed.add(12)
        #expect(failed.refuses(12))
        #expect(!failed.refuses(11))
        #expect(failed.chapters == [12])
    }

    @Test func aTargetInItReadsItAgain() {
        var failed = FailedChapters()
        failed.add(12)
        failed.retry(12)
        #expect(!failed.refuses(12))
        // And a second failure is kept again.
        failed.add(12)
        #expect(failed.refuses(12))
    }
}

/// reader-ui-12: layouts a paged reader puts off while a finger turns a page keep the pages
/// when every one of them only changed the colors.
struct DeferredLayoutTests {
    @Test func noneIsPutOffAtFirst() {
        #expect(DeferredLayout().keepsPages == nil)
    }

    @Test func colorChangesAloneKeepThePages() {
        var layout = DeferredLayout()
        layout.ask(keepingPages: true)
        layout.ask(keepingPages: true)
        #expect(layout.keepsPages == true)
    }

    @Test func anyOtherChangeLaysOutAnew() {
        var layout = DeferredLayout()
        layout.ask(keepingPages: true)
        layout.ask(keepingPages: false)
        layout.ask(keepingPages: true)
        #expect(layout.keepsPages == false)
    }
}
