import CoreGraphics
import SwiftUI
import Testing
@testable import HereBook

/// The full player's collapse is its expand played backwards (requests-11 decision 74): a
/// drag down from the large height first fades the cover and title block out with their
/// room whole, then closes the room at the rate the expand opens it, so the controls rise
/// toward the top bar while the sheet starts down; a release back at large opens it again;
/// the expand keeps decision 65's timing.
struct PlayerCollapseTests {
    /// Measured on the iPhone 18 Pro simulator (iOS 27.2): the large sheet rests at 778
    /// points; the compact detent is 224 at the default text size, 397 at AX5 in Chinese.
    static let large: CGFloat = 778
    static let compact: CGFloat = 224
    /// The cover and title block's room at the default text size (cover 220, spacing 24,
    /// title block about 70, padding 24), measured from the expand's frames: 332 to 340.
    static let room: CGFloat = 332

    @Test func theExpandKeepsDecision65sTiming() {
        #expect(PlayerCollapse.animation == .smooth(duration: 0.35))
        // The cover fades in only once its room is nearly open.
        #expect(PlayerCollapse.headerFadeDelay == 0.3)
        #expect(PlayerCollapse.coverFadeIn == .easeIn(duration: 0.2).delay(0.3))
    }

    /// The closing edge of the room never cuts a visible cover or title (requests-11 review:
    /// the title was sliced at the progress bar while still 77% opaque): the room is whole
    /// until they are gone, at every point of the way and at every span.
    @Test func theCoverAndTitleAreGoneBeforeTheirRoomStartsClosing() {
        for span: CGFloat in [554, 381, 304, 200, 60] {
            for travel in stride(from: CGFloat(0), through: span + 40, by: 0.5) {
                let progress = PlayerCollapse.progress(travel: travel, span: span)
                if progress.collapse > 0 {
                    #expect(PlayerCollapse.opacity(progress.fade) == 0, "span \(span), travel \(travel)")
                }
            }
        }
        let start = PlayerCollapse.progress(travel: 10, span: Self.large - Self.compact)
        #expect(abs(PlayerCollapse.opacity(start.fade) - 0.5) < 1e-9)
        #expect(start.collapse == 0)
        let faded = PlayerCollapse.progress(travel: PlayerCollapse.fadeTravel, span: Self.large - Self.compact)
        #expect(faded.fade == 1)
        #expect(faded.collapse == 0)
    }

    /// The expand opens the room over the sheet's last 100 points or so (3.3 points of room
    /// a point); backwards, the room is closed long before the sheet has come down by half
    /// the room's height, and the controls rise while it closes (more room closes than the
    /// sheet comes down).
    @Test func theRoomClosesAtTheExpandsRate() {
        let span = Self.large - Self.compact
        #expect(abs(PlayerCollapse.progress(travel: 70, span: span).collapse - 0.5) < 1e-9)
        #expect(PlayerCollapse.progress(travel: 120, span: span).collapse == 1)
        #expect(PlayerCollapse.progress(travel: Self.room / 2, span: span).collapse == 1)
        #expect(Self.room / PlayerCollapse.closingTravel > 3)
        for travel: CGFloat in [0, -5] {
            let none = PlayerCollapse.progress(travel: travel, span: span)
            #expect(none.fade == 0 && none.collapse == 0)
        }
    }

    /// Whatever the text size, a drag let go past the midpoint (where the sheet goes to
    /// compact) has nothing left to close: at AX5 the span is 381 points, an error or the
    /// notice can shorten it more.
    @Test func theRoomIsClosedByTheMidpoint() {
        for span: CGFloat in [554, 381, 304, 240, 200, 120, 30] {
            #expect(PlayerCollapse.progress(travel: span / 2, span: span).collapse == 1, "span \(span)")
        }
        // A short span shortens both stretches in proportion: 200 points, 100 to the midpoint.
        let short = PlayerCollapse.progress(travel: 50, span: 200)
        #expect(abs(short.collapse - (50 - 100.0 / 6) / (100.0 * 5 / 6)) < 1e-9)
        // No span, no drag.
        let none = PlayerCollapse.progress(travel: 40, span: 0.5)
        #expect(none.fade == 0 && none.collapse == 0)
    }

    @Test func letGoEarlyTheCoverGoesFirstThenTheRoom() {
        #expect(PlayerCollapse.coverFadeOut == .easeOut(duration: 0.1))
        #expect(PlayerCollapse.closingAfterFade == PlayerCollapse.animation.delay(0.1))
    }

    @Test func thePaddingsTightenWithTheCollapse() {
        #expect(PlayerCollapse.interpolate(PlayerCollapse.topPadding, 0) == 24)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.topPadding, 1) == 8)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.topPadding, 0.5) == 16)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.bottomPadding, 1) == 12)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.spacing, 0) == 24)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.spacing, 1) == 16)
        // Out of range is held at the ends.
        #expect(PlayerCollapse.interpolate(PlayerCollapse.spacing, 1.4) == 16)
        #expect(PlayerCollapse.interpolate(PlayerCollapse.spacing, -1) == 24)
        #expect(PlayerCollapse.opacity(0.25) == 0.75)
        #expect(PlayerCollapse.opacity(1.5) == 0)
        #expect(PlayerCollapse.opacity(-1) == 1)
    }

    /// After a swipe up, the sheet's reports only grow until it rests at large (as logged:
    /// 596.8, 768.7, 778): none of them is a drag.
    @Test func reportsOnTheWayUpToLargeAreNotADrag() {
        var drag = PlayerSheetDrag()
        for height: CGFloat in [596.8, 596.8, 768.7, 778] {
            drag.measured(height: height, compactHeight: Self.compact, follows: true)
            #expect(drag.isAtRest)
        }
        #expect(drag.largeHeight == 778)
    }

    /// The sheet's heights as logged during a drag down: 746.9, 715.4, 684, 652.7.
    @Test func aDragDownFadesThenClosesInStep() {
        var drag = PlayerSheetDrag()
        drag.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        drag.measured(height: 768, compactHeight: Self.compact, follows: true)
        #expect(abs(drag.fade - 0.5) < 1e-9)
        #expect(drag.collapse == 0)
        drag.measured(height: 746.9, compactHeight: Self.compact, follows: true)
        #expect(drag.fade == 1)
        #expect(abs(drag.collapse - (778 - 746.9 - 20) / 100) < 1e-9)
        drag.measured(height: 684, compactHeight: Self.compact, follows: true)
        #expect(abs(drag.collapse - 0.74) < 1e-9)
        drag.measured(height: 652.7, compactHeight: Self.compact, follows: true)
        #expect(drag.collapse == 1)
        // On toward compact and past it (a drag on toward closing): closed.
        drag.measured(height: Self.compact, compactHeight: Self.compact, follows: true)
        #expect(drag.collapse == 1)
        drag.measured(height: 120, compactHeight: Self.compact, follows: true)
        #expect(drag.collapse == 1)
        #expect(drag.largeHeight == 778)
        // Back up under the finger, it opens again step by step.
        drag.measured(height: 718, compactHeight: Self.compact, follows: true)
        #expect(abs(drag.collapse - 0.4) < 1e-9)
        #expect(!drag.isAtRest)
    }

    @Test func letGoBackAtLargeItOpensAgainAnimated() {
        var drag = PlayerSheetDrag()
        drag.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        drag.measured(height: 671, compactHeight: Self.compact, follows: true)
        let dragged = drag
        drag.measured(height: 670, compactHeight: Self.compact, follows: true)
        // A step of the drag is followed as it is, not animated.
        #expect(!drag.returnsToRest(from: dragged))
        let beforeRelease = drag
        drag.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        #expect(drag.isAtRest)
        #expect(drag.returnsToRest(from: beforeRelease))
        // At rest, nothing more.
        #expect(!drag.returnsToRest(from: drag))
        // A drag that only began to fade the cover returns too.
        var faded = PlayerSheetDrag()
        faded.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        faded.measured(height: 770, compactHeight: Self.compact, follows: true)
        let fading = faded
        faded.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        #expect(faded.returnsToRest(from: fading))
    }

    /// The compact layout, a pushed page, landscape, a regular width or Reduce Motion: no
    /// drag is followed, and the next large rest is measured afresh.
    @Test func notFollowingStartsOver() {
        var drag = PlayerSheetDrag()
        drag.measured(height: Self.large, compactHeight: Self.compact, follows: true)
        drag.measured(height: 500, compactHeight: Self.compact, follows: true)
        drag.measured(height: 383.3, compactHeight: Self.compact, follows: false)
        #expect(drag == PlayerSheetDrag())
        #expect(drag.isAtRest)
        #expect(drag.largeHeight == 0)
    }

    @Test func aSheetNoTallerThanCompactIsNoDrag() {
        var drag = PlayerSheetDrag()
        drag.measured(height: 224.5, compactHeight: Self.compact, follows: true)
        drag.measured(height: 200, compactHeight: Self.compact, follows: true)
        #expect(drag.isAtRest)
    }
}
