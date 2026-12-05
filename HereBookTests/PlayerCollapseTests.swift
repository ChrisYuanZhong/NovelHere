import CoreGraphics
import QuartzCore
import SwiftUI
import Testing
@testable import HereBook

/// The full player's layout is one function of the sheet's height between its compact and
/// large heights, followed both ways while a finger drags the sheet and as it settles
/// (requests-12 decision 76): the sheet's travel from its heights, the large layout's share
/// from the travel, and each part's room, scale, opacity and lengths from that share.
struct PlayerCollapseTests {
    /// Measured on the iPhone 18 Pro simulator (iOS 27.2): the large sheet rests at 778
    /// points; the compact detent is 224 at the default text size.
    static let large: CGFloat = 778
    static let compact: CGFloat = 224

    /// A grid over the way, ends included.
    static let steps: [CGFloat] = (0...200).map { CGFloat($0) / 200 }

    // MARK: - The sheet's travel

    @Test func theTravelIsTheSheetsWayFromCompactToLarge() {
        #expect(PlayerCollapse.travel(height: Self.compact, compact: Self.compact, large: Self.large) == 0)
        #expect(PlayerCollapse.travel(height: Self.large, compact: Self.compact, large: Self.large) == 1)
        #expect(PlayerCollapse.travel(height: 501, compact: Self.compact, large: Self.large) == 0.5)
        // Below compact (on the way to closing) and the sheet's own rounding: held at the ends.
        #expect(PlayerCollapse.travel(height: 120, compact: Self.compact, large: Self.large) == 0)
        #expect(PlayerCollapse.travel(height: 778.4, compact: Self.compact, large: Self.large) == 1)
        // At rest at compact the sheet reported 224.06 for a 224-point detent: the end, exactly.
        #expect(PlayerCollapse.travel(height: 224.06, compact: Self.compact, large: Self.large) == 0)
        #expect(PlayerCollapse.travel(height: 777.7, compact: Self.compact, large: Self.large) == 1)
        #expect(PlayerCollapse.travel(height: 225, compact: Self.compact, large: Self.large)! > 0)
        // Heights not known apart: no way to follow.
        #expect(PlayerCollapse.travel(height: 300, compact: 400, large: 400.5) == nil)
        #expect(PlayerCollapse.travel(height: 300, compact: 480, large: 400) == nil)
    }

    /// The large height before it is first measured is the screen less the window's safe area
    /// (the status bar's band above the large sheet, the home indicator's below it): 62 + 34
    /// on the iPhone 18 Pro, 59 + 34 on an iPhone 15 Pro.
    @Test func theLargeHeightIsMeasuredElseEstimated() {
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 874) == 778)
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 852, inset: 59 + 34) == 759)
        #expect(PlayerSheetTravel.largeHeight(measured: 781, screenHeight: 874, inset: 59 + 34) == 781)
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 0) == nil)
    }

    // MARK: - The large layout's share

    @Test func theShareStartsWithTheDragAndEndsExactly() {
        #expect(PlayerCollapse.progress(travel: 0) == 0)
        #expect(PlayerCollapse.progress(travel: 1) == 1)
        #expect(PlayerCollapse.progress(travel: -0.2) == 0)
        #expect(PlayerCollapse.progress(travel: 1.3) == 1)
        // The travel squared: something changes from the first point, the most near large.
        #expect(PlayerCollapse.progress(travel: 0.05) > 0)
        #expect(PlayerCollapse.progress(travel: 0.5) == 0.25)
        #expect(PlayerCollapse.progress(travel: 0.75) == 0.5625)
        let nearCompact = PlayerCollapse.progress(travel: 0.1) - PlayerCollapse.progress(travel: 0)
        let nearLarge = PlayerCollapse.progress(travel: 1) - PlayerCollapse.progress(travel: 0.9)
        #expect(nearLarge > 15 * nearCompact)
    }

    @Test func everyPartMovesOneWayOnly() {
        for (a, b) in zip(Self.steps, Self.steps.dropFirst()) {
            #expect(PlayerCollapse.progress(travel: a) < PlayerCollapse.progress(travel: b))
            #expect(PlayerCollapse.headerShare(a) <= PlayerCollapse.headerShare(b))
            #expect(PlayerCollapse.headerOpacity(a) <= PlayerCollapse.headerOpacity(b))
            #expect(PlayerCollapse.chapterRoom(a) <= PlayerCollapse.chapterRoom(b))
            #expect(PlayerCollapse.chapterOpacity(a) <= PlayerCollapse.chapterOpacity(b))
            #expect(PlayerCollapse.lowerOpacity(a) <= PlayerCollapse.lowerOpacity(b))
            #expect(PlayerCollapse.barOpacity(a) >= PlayerCollapse.barOpacity(b))
            for lengths in [PlayerCollapse.topPadding, PlayerCollapse.bottomPadding, PlayerCollapse.spacing] {
                #expect(PlayerCollapse.length(lengths, at: a) <= PlayerCollapse.length(lengths, at: b))
            }
        }
    }

    /// At compact (0) the compact layout, exactly; at large (1) the large one.
    @Test func theEndsAreTheTwoLayouts() {
        #expect(PlayerCollapse.headerShare(0) == 0)
        #expect(PlayerCollapse.headerOpacity(0) == 0)
        #expect(PlayerCollapse.chapterRoom(0) == 0)
        #expect(PlayerCollapse.chapterOpacity(0) == 0)
        #expect(PlayerCollapse.lowerOpacity(0) == 0)
        #expect(PlayerCollapse.barOpacity(0) == 1)
        #expect(PlayerCollapse.showsBarHeader(0))
        #expect(PlayerCollapse.length(PlayerCollapse.topPadding, at: 0) == 8)
        #expect(PlayerCollapse.length(PlayerCollapse.bottomPadding, at: 0) == 12)
        #expect(PlayerCollapse.length(PlayerCollapse.spacing, at: 0) == 16)

        #expect(PlayerCollapse.headerShare(1) == 1)
        #expect(PlayerCollapse.headerOpacity(1) == 1)
        #expect(PlayerCollapse.chapterRoom(1) == 1)
        #expect(PlayerCollapse.chapterOpacity(1) == 1)
        #expect(PlayerCollapse.lowerOpacity(1) == 1)
        #expect(PlayerCollapse.barOpacity(1) == 0)
        #expect(!PlayerCollapse.showsBarHeader(1))
        #expect(PlayerCollapse.length(PlayerCollapse.topPadding, at: 1) == 24)
        #expect(PlayerCollapse.length(PlayerCollapse.bottomPadding, at: 1) == 24)
        #expect(PlayerCollapse.length(PlayerCollapse.spacing, at: 1) == 24)
    }

    @Test func eachPartAtItsShareOfTheWay() {
        // The cover and title block: room and scale in step, fading in over the first fifth.
        #expect(PlayerCollapse.headerShare(0.4) == 0.4)
        #expect(abs(PlayerCollapse.headerOpacity(0.1) - 0.5) < 1e-9)
        #expect(PlayerCollapse.headerOpacity(0.2) == 1)
        // The top bar's header goes as they come, and is gone once they are whole.
        #expect(abs(PlayerCollapse.barOpacity(0.1) - 0.5) < 1e-9)
        #expect(PlayerCollapse.showsBarHeader(0.19))
        #expect(!PlayerCollapse.showsBarHeader(0.2))
        // Previous / Next Chapter: the room from 40% to 80%, then the row fades in.
        #expect(PlayerCollapse.chapterRoom(0.4) == 0)
        #expect(abs(PlayerCollapse.chapterRoom(0.6) - 0.5) < 1e-9)
        #expect(PlayerCollapse.chapterRoom(0.8) == 1)
        #expect(PlayerCollapse.chapterOpacity(0.8) == 0)
        #expect(abs(PlayerCollapse.chapterOpacity(0.9) - 0.5) < 1e-9)
        #expect(PlayerCollapse.chapterOpacity(1) == 1)
        // The voice, cloud status and buffer bar over the last 40%.
        #expect(PlayerCollapse.lowerOpacity(0.6) == 0)
        #expect(abs(PlayerCollapse.lowerOpacity(0.8) - 0.5) < 1e-9)
        // Lengths in proportion.
        #expect(PlayerCollapse.length(PlayerCollapse.topPadding, at: 0.5) == 16)
        #expect(PlayerCollapse.length(PlayerCollapse.spacing, at: 0.25) == 18)
        #expect(PlayerCollapse.length(PlayerCollapse.spacing, at: 1.4) == 24)
        #expect(PlayerCollapse.length(PlayerCollapse.spacing, at: -1) == 16)
    }

    /// No frame shows the chapter buttons cut by their room's edge, or the top bar's header
    /// together with a cover too faint to read as its replacement.
    @Test func nothingShowsCutOrDoubled() {
        for progress in Self.steps {
            if PlayerCollapse.chapterOpacity(progress) > 0 {
                #expect(PlayerCollapse.chapterRoom(progress) == 1, "progress \(progress)")
            }
            if !PlayerCollapse.showsBarHeader(progress) {
                #expect(PlayerCollapse.barOpacity(progress) == 0, "progress \(progress)")
            }
            #expect(abs(PlayerCollapse.headerOpacity(progress) + PlayerCollapse.barOpacity(progress) - 1) < 1e-9)
        }
    }

    /// With the default text size's measured parts (the cover and title block's room 387
    /// points with the fake lyric's three lines, from this build's frames: Stop 118.7 points
    /// under the grabber at compact, 530 at large; the chapter row 40; the top bar 70; the
    /// sheet's bottom edge 34 above the screen's): as a finger drags the sheet up, the moves
    /// rise with it, slower than the finger, as the room opens above them, then come down
    /// into their large places over the last third of the way, as the expand the owner liked
    /// brought them down (measured: Play rose 195 points and came back down 50); and the
    /// room under Speed and Sleep Timer stays at least 100 points over the upper half of the
    /// way, where a flick down is let go, for the sheet to come down into while the layout's
    /// next frame is drawn.
    @Test func theMovesRiseThenSettleAndKeepRoomUnderThem() {
        let room: CGFloat = 387, chapterRow: CGFloat = 40, bar: CGFloat = 70
        let progressRow: CGFloat = 24, moves: CGFloat = 44, speed: CGFloat = 35
        func layout(travel: CGFloat) -> (playTop: CGFloat, underSpeed: CGFloat) {
            let height = Self.compact + (Self.large - Self.compact) * travel
            let sheetTop = 840 - height
            let p = PlayerCollapse.progress(travel: travel)
            let spacing = PlayerCollapse.length(PlayerCollapse.spacing, at: p)
            let movesTop = bar + PlayerCollapse.length(PlayerCollapse.topPadding, at: p)
                + room * PlayerCollapse.headerShare(p) + progressRow + spacing
            let speedBottom = movesTop + moves + chapterRow * PlayerCollapse.chapterRoom(p) + spacing + speed
            return (sheetTop + movesTop, height - speedBottom)
        }
        #expect(abs(layout(travel: 0).underSpeed - 11) < 1)
        #expect(abs(layout(travel: 1).underSpeed - 106) < 1)
        // Rising with the finger up to two thirds of the way...
        let turn: CGFloat = 0.675
        for (a, b) in zip(Self.steps, Self.steps.dropFirst()) where b <= turn {
            #expect(layout(travel: b).playTop < layout(travel: a).playTop, "travel \(b)")
        }
        let highest = layout(travel: turn).playTop
        #expect(abs(layout(travel: 0).playTop - highest - 187) < 5)
        // ...then down into place, as the expand brought them.
        for (a, b) in zip(Self.steps, Self.steps.dropFirst()) where a >= turn {
            #expect(layout(travel: b).playTop >= layout(travel: a).playTop, "travel \(b)")
        }
        #expect(abs(layout(travel: 1).playTop - highest - 44) < 5)
        for travel in Self.steps where travel >= 0.5 {
            #expect(layout(travel: travel).underSpeed >= 100, "travel \(travel)")
        }
    }

    // MARK: - Following the sheet

    /// A drag's reports are followed as they come; nothing is pending after them.
    @Test func aFingersStepIsFollowedAtOnce() {
        var follow = PlayerSheetFollow(travel: 1)
        #expect(follow.report(0.84, animating: false) == .still)
        #expect(follow.travel == 0.84)
        // A flick's first long step is still the finger's (it once passed for a settle).
        #expect(follow.report(0.66, animating: false) == .still)
        #expect(follow.travel == 0.66)
        #expect(!follow.isSettling)
    }

    /// Let go, the sheet reports where it settles while the system animates it there: the
    /// layout goes with it as drawn, only ever toward where it settles and never past it
    /// (the system's spring overshoots), and ends where it settled, exactly.
    @Test func aSettleGoesWithTheSheetAsDrawn() {
        var follow = PlayerSheetFollow(travel: 0.657)
        #expect(follow.report(0, animating: true) == .settle)
        #expect(follow.travel == 0.657)
        #expect(follow.settle == PlayerSheetFollow.Settle(from: 0.657, to: 0))
        // The same landing reported again (the detent's change) goes on.
        #expect(follow.report(0, animating: true) == .none)
        follow.frame(0.6)
        #expect(follow.travel == 0.6)
        // A frame read a little earlier than the last (the first, read a frame in before the
        // spring had begun) does not take the layout back.
        follow.frame(0.62)
        #expect(follow.travel == 0.6)
        follow.frame(0.5)
        #expect(follow.travel == 0.5)
        follow.frame(-0.01)
        #expect(follow.travel == 0)
        follow.frame(0.02)
        #expect(follow.travel == 0)
        follow.settled()
        #expect(follow.travel == 0)
        #expect(!follow.isSettling)
        // Up, the same.
        #expect(follow.report(1, animating: true) == .settle)
        follow.frame(0.3)
        #expect(follow.travel == 0.3)
        follow.frame(0.25)
        #expect(follow.travel == 0.3)
        follow.frame(1.02)
        #expect(follow.travel == 1)
    }

    /// Requests-12 review: a settle begun from a stale height (one reported in landscape),
    /// then a report back at the travel the layout shows, left the settle pending: the layout
    /// went on to the stale height and stayed there, almost compact on the large sheet. A
    /// later report always ends a settle under way.
    @Test func aLaterReportEndsASettle() {
        var follow = PlayerSheetFollow(travel: 1)
        #expect(follow.report(0.289, animating: true) == .settle)
        #expect(follow.report(1, animating: false) == .still)
        #expect(!follow.isSettling)
        #expect(follow.travel == 1)
        follow.frame(0.289)
        follow.settled()
        #expect(follow.travel == 1)
        // Back at the travel shown while the sheet animates: nothing to go through.
        #expect(follow.report(0.289, animating: true) == .settle)
        #expect(follow.report(1, animating: true) == .still)
        #expect(!follow.isSettling)
        // Caught by the finger mid-settle: followed from there.
        #expect(follow.report(0, animating: true) == .settle)
        follow.frame(0.6)
        #expect(follow.report(0.62, animating: false) == .still)
        #expect(follow.travel == 0.62)
        #expect(!follow.isSettling)
    }

    /// The compact height itself moving at compact (the Play First notice coming or going)
    /// animates the sheet, but the layout stays compact.
    @Test func theCompactHeightMovingIsNotASettle() {
        var follow = PlayerSheetFollow(travel: 0)
        #expect(follow.report(0, animating: true) == .still)
        #expect(!follow.isSettling)
        #expect(follow.travel == 0)
    }

    @Test func aTravelNotFollowedIsSetEndingASettle() {
        var follow = PlayerSheetFollow(travel: 0.4)
        _ = follow.report(1, animating: true)
        follow.set(0)
        #expect(follow.travel == 0)
        #expect(!follow.isSettling)
        // Changes the layout does not follow (iPhone landscape, regular width) keep decision
        // 65's timing.
        #expect(PlayerCollapse.animation == .smooth(duration: 0.35))
    }

    // MARK: - The system's spring

    /// The sheet's settle as the system ran it (logged in the simulator, iOS 27.2, a flick
    /// down let go 364 points above compact): a `CASpringAnimation` of mass 1, stiffness
    /// 333.33, damping 29.21 and initial velocity 6.187, its drawn height read at each frame.
    /// The spring as evaluated matches every frame within a quarter point.
    @Test func theSpringIsTheSystems() {
        let spring = Spring(mass: 1, stiffness: 333.3333332805039, damping: 29.21186973129399)
        let velocity = 6.187
        let frames: [(time: Double, offset: Double)] = [
            (0.0275, 288.17), (0.0465, 230.40), (0.0612, 187.74), (0.0939, 108.37), (0.1106, 77.48),
            (0.1273, 52.87), (0.1439, 33.91), (0.1606, 19.78), (0.1772, 9.66), (0.1939, 2.73),
            (0.2106, -1.72), (0.2439, -5.62), (0.2606, -6.00),
        ]
        for frame in frames {
            #expect(abs(364 * spring.remaining(after: frame.time, initialVelocity: velocity) - frame.offset) < 0.25, "at \(frame.time)")
        }
        #expect(spring.remaining(after: 0, initialVelocity: velocity) == 1)
        #expect(spring.remaining(after: -1, initialVelocity: velocity) == 1)
        #expect(abs(spring.remaining(after: 0.515, initialVelocity: velocity)) < 0.02)
    }

    /// Critically damped and overdamped springs start at their whole way and go to rest.
    @Test func everySpringStartsWholeAndComesToRest() {
        for damping in [20, 36.514837, 60] {
            let spring = Spring(mass: 1, stiffness: 333.3333, damping: damping, allowOverDamping: true)
            #expect(abs(spring.remaining(after: 0.0001, initialVelocity: 4) - 1) < 0.01, "damping \(damping)")
            #expect(abs(spring.remaining(after: 3, initialVelocity: 4)) < 0.01, "damping \(damping)")
        }
        let critical = Spring(mass: 1, stiffness: 400, damping: 40)
        #expect(abs(critical.remaining(after: 0.1, initialVelocity: 0) - 3 * exp(-2)) < 1e-9)
    }

    /// The spring read off a system animation is that animation's, overdamped only where it
    /// allows it, as Core Animation runs it.
    @Test func theSpringFollowsItsAnimation() {
        let animation = CASpringAnimation()
        animation.mass = 1
        animation.stiffness = 333.3333
        animation.damping = 60
        #expect(Spring(animation) == Spring(mass: 1, stiffness: 333.3333, damping: 60))
        animation.allowsOverdamping = true
        #expect(Spring(animation) == Spring(mass: 1, stiffness: 333.3333, damping: 60, allowOverDamping: true))
    }

    // MARK: - The state's word

    /// Requests-12 review: with Show Sentence as Lyrics off, the state's word on its own line
    /// over the times (AX2 and up) left the row in one step at a fifth of the way, and the
    /// controls under it jumped 40 points mid-drag. Its room now closes with its fade, and is
    /// closed when it goes.
    @Test func theWordsRoomClosesWithItsFade() {
        let word: CGFloat = 38, spacing: CGFloat = 2
        func room(_ progress: CGFloat) -> CGFloat {
            PlayerCollapse.showsBarHeader(progress)
                ? TimeRowLayout.wordLinesRoom(word: word, lineSpacing: spacing, room: PlayerCollapse.barRoom(progress))
                : 0
        }
        #expect(room(0) == 40)
        #expect(abs(room(0.1) - 20) < 1e-9)
        #expect(room(0.2) == 0)
        for (a, b) in zip(Self.steps, Self.steps.dropFirst()) {
            #expect(room(b) <= room(a))
            // No step longer than the grid's share of the room.
            #expect(room(a) - room(b) <= 40 * 0.005 / PlayerCollapse.headerFade + 1e-9, "progress \(b)")
        }
        // Just before it goes, next to nothing is left of it.
        #expect(room(0.1999) < 0.05)
        #expect(abs(Double(PlayerCollapse.barRoom(0.15)) - PlayerCollapse.barOpacity(0.15)) < 1e-9)
    }

    /// The word is offered its room's height and shows its top down to it; offered none, it
    /// is whole.
    @Test func theWordShowsDownToItsRoom() {
        #expect(TopReveal.height(offered: nil, content: 38) == 38)
        #expect(TopReveal.height(offered: .infinity, content: 38) == 38)
        #expect(TopReveal.height(offered: 20, content: 38) == 20)
        #expect(TopReveal.height(offered: 60, content: 38) == 38)
        #expect(TopReveal.height(offered: -2, content: 38) == 0)
    }

    // MARK: - Revealed height

    /// requests-12, "the next chapter button is missing in the full player": the chapter
    /// row's `ViewThatFits` was measured with no height (its one-line choice fit) and placed
    /// with the height measured, which it found a hair too short for that choice at some
    /// text sizes, so it laid out its two-line fallback and the reveal cut Next Chapter off.
    /// The content is now offered the same width and no height both times.
    @Test func theRevealOffersItsContentNoHeight() {
        let proposal = RevealedHeight.contentProposal(width: 354)
        #expect(proposal.width == 354)
        #expect(proposal.height == nil)
        #expect(RevealedHeight.contentProposal(width: nil) == .unspecified)
    }
}
