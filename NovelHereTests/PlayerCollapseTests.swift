import CoreGraphics
import QuartzCore
import SwiftUI
import Testing
@testable import NovelHere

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
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 874, inset: 62 + 34) == 778)
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 852, inset: 59 + 34) == 759)
        #expect(PlayerSheetTravel.largeHeight(measured: 781, screenHeight: 874, inset: 59 + 34) == 781)
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 0, inset: 62 + 34) == nil)
        // The status bar's place not known: no height, never a guess.
        #expect(PlayerSheetTravel.largeHeight(measured: nil, screenHeight: 874, inset: nil) == nil)
    }

    // MARK: - The large layout's share

    @Test func theShareStartsWithTheDragAndEndsExactly() {
        #expect(PlayerCollapse.progress(travel: 0) == 0)
        #expect(PlayerCollapse.progress(travel: 1) == 1)
        #expect(PlayerCollapse.progress(travel: -0.2) == 0)
        #expect(PlayerCollapse.progress(travel: 1.3) == 1)
        // The travel itself: something changes from the first point, at a steady rate.
        #expect(PlayerCollapse.progress(travel: 0.05) == 0.05)
        #expect(PlayerCollapse.progress(travel: 0.5) == 0.5)
        #expect(PlayerCollapse.progress(travel: 0.75) == 0.75)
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
        // Previous / Next Chapter: the room and the row's scale in step, the row fading in
        // over the last fifth.
        #expect(PlayerCollapse.chapterRoom(0.4) == 0.4)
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

    /// No frame shows the chapter buttons much smaller than their size (drawn at their room's
    /// share, they are never cut by its edge), or the top bar's header together with a cover
    /// too faint to read as its replacement.
    @Test func nothingShowsCutOrDoubled() {
        for progress in Self.steps {
            if PlayerCollapse.chapterOpacity(progress) > 0 {
                #expect(PlayerCollapse.chapterRoom(progress) >= PlayerCollapse.chapterFadeStart, "progress \(progress)")
            }
            if !PlayerCollapse.showsBarHeader(progress) {
                #expect(PlayerCollapse.barOpacity(progress) == 0, "progress \(progress)")
            }
            #expect(abs(PlayerCollapse.headerOpacity(progress) + PlayerCollapse.barOpacity(progress) - 1) < 1e-9)
        }
    }

    /// The player's column between the heights, from its parts as measured on the iPhone 18
    /// Pro simulator at the default text size (iOS 27.2), in points down the sheet's layout:
    /// the top bar (70), the cover and title block's room (220 + 24 + the title block + 24:
    /// 382.33 with a one-line chapter title, the sentence's three lines and the author), the
    /// chapter's progress (22.33, and the state's word's line under the times where it has
    /// one), the moves (44), Previous / Next Chapter's room (20 + 18), the Play First notice,
    /// Speed and Sleep Timer (35.67), the last error, and the voice, cloud status and buffer
    /// bar under them at large.
    private struct Column {
        var header: CGFloat = 382.33
        var word: CGFloat = 0
        var notice: CGFloat = 0
        var error: CGFloat = 0

        /// Each part's top (and Speed and Sleep Timer's bottom) at `p`, with its opacity.
        func parts(at p: CGFloat) -> [(name: String, y: CGFloat, opacity: Double)] {
            let spacing = PlayerCollapse.length(PlayerCollapse.spacing, at: p)
            let top = 70 + PlayerCollapse.length(PlayerCollapse.topPadding, at: p)
            let progress = top + header * PlayerCollapse.headerShare(p)
            let wordRoom = word > 0 ? (word + 2) * PlayerCollapse.barRoom(p) : 0
            let moves = progress + 8 + wordRoom + 14.33 + spacing
            let notice = moves + 44 + 38 * PlayerCollapse.chapterRoom(p) + spacing
            let speed = notice + (self.notice > 0 ? self.notice + spacing : 0)
            let error = speed + 35.67 + spacing
            let lower = error + (self.error > 0 ? self.error + spacing : 0)
            var parts: [(name: String, y: CGFloat, opacity: Double)] = [
                ("title block's bottom", top + p * (header - 24), PlayerCollapse.headerOpacity(p)),
                ("progress", progress, 1),
                ("Play", moves + 22, 1),
                ("chapter row", moves + 44 + 20 * PlayerCollapse.chapterRoom(p), PlayerCollapse.chapterOpacity(p)),
                ("Speed and Sleep Timer", speed, 1),
                ("Speed and Sleep Timer's bottom", speed + 35.67, 1),
                ("lower section", lower, p > 0 ? PlayerCollapse.lowerOpacity(p) : 0),
            ]
            if self.notice > 0 { parts.append(("notice", notice, 1)) }
            if self.error > 0 { parts.append(("error", error, 1)) }
            return parts
        }

        /// The compact detent: the column's last row, and its bottom padding (12) under it.
        var compactHeight: CGFloat {
            let parts = parts(at: 0)
            let last = error > 0
                ? parts.first { $0.name == "error" }!.y + error
                : parts.first { $0.name == "Speed and Sleep Timer's bottom" }!.y
            return (last + 12).rounded(.up)
        }
    }

    /// The floating sheet as drawn (measured on the iPhone 18 Pro simulator): at compact at
    /// 0.9602 of its size, its content's bottom 833.4 points down the screen; whole at
    /// large, its bottom at 840; both in proportion between.
    private struct Sheet {
        var large: CGFloat = 778
        var compactScale: CGFloat = 0.9602
        var compactBottom: CGFloat = 833.4
        var largeBottom: CGFloat = 840

        /// A point `y` down the layout, on the screen, with the sheet `travel` of the way.
        func screenY(_ y: CGFloat, travel: CGFloat, compact: CGFloat) -> CGFloat {
            let scale = compactScale + (1 - compactScale) * travel
            let bottom = compactBottom + (largeBottom - compactBottom) * travel
            let height = compact + (large - compact) * travel
            return bottom - scale * height + scale * y
        }
    }

    /// As the sheet goes down, every part that shows goes down with it, never back up; as it
    /// goes up, up (the owner's request: with the progress the travel squared, going down,
    /// Play first rose about 50 points). Only a part the large layout puts lower on the screen
    /// than the compact one does (Speed and Sleep Timer under the Play First notice on a
    /// shorter screen) goes the other way, and then all the way, never turning back; on the
    /// iPhone 18 Pro, none. Checked with a one- and a two-line chapter title, Show Sentence as Lyrics off
    /// with the state's word on a line of its own, the Play First notice, the last error,
    /// and on a shorter and a taller screen (their large heights estimated, the sheet drawn
    /// as on the iPhone 18 Pro).
    @Test func everyPartGoesOnlyTheWayTheSheetGoes() {
        let columns: [(String, Column)] = [
            ("default", Column()),
            ("two-line chapter title", Column(header: 406.33)),
            ("lyrics off, the word on its own line", Column(header: 340.67, word: 20)),
            ("Play First notice", Column(notice: 53)),
            ("last error", Column(error: 15.67)),
        ]
        let sheets: [(String, Sheet)] = [
            ("iPhone 18 Pro", Sheet()),
            ("shorter screen", Sheet(large: 728, compactBottom: 771.4, largeBottom: 778)),
            ("taller screen", Sheet(large: 860, compactBottom: 915.4, largeBottom: 922)),
        ]
        for (sheetName, sheet) in sheets {
            for (columnName, column) in columns {
                let compact = column.compactHeight
                let atCompact = column.parts(at: 0), atLarge = column.parts(at: 1)
                for index in atCompact.indices {
                    let name = atCompact[index].name
                    let lowerAtLarge = sheet.screenY(atLarge[index].y, travel: 1, compact: compact)
                        > sheet.screenY(atCompact[index].y, travel: 0, compact: compact)
                    var down: CGFloat = 0, up: CGFloat = 0
                    for (a, b) in zip(Self.steps, Self.steps.dropFirst()) {
                        // Going down, from `b` of the way to `a`, where the part shows at both.
                        let from = column.parts(at: PlayerCollapse.progress(travel: b))[index]
                        let to = column.parts(at: PlayerCollapse.progress(travel: a))[index]
                        guard from.opacity > 0, to.opacity > 0 else { continue }
                        let move = sheet.screenY(to.y, travel: a, compact: compact)
                            - sheet.screenY(from.y, travel: b, compact: compact)
                        if move > 0 { down += move } else { up -= move }
                    }
                    #expect(up < 1e-6 || (lowerAtLarge && down < 1e-6), "\(name), \(columnName), \(sheetName): \(down) down, \(up) up")
                    if sheetName == "iPhone 18 Pro" {
                        #expect(up < 1e-6, "\(name), \(columnName): \(up) up")
                    }
                }
            }
        }
        // The default layout's ends, as measured: Play 751 points down the screen at compact,
        // 607 at large.
        let play = { (travel: CGFloat) in
            Sheet().screenY(
                Column().parts(at: PlayerCollapse.progress(travel: travel)).first { $0.name == "Play" }!.y,
                travel: travel, compact: Column().compactHeight)
        }
        #expect(Column().compactHeight == 224)
        #expect(abs(play(0) - 751.1) < 0.5)
        #expect(abs(play(1) - 606.7) < 0.5)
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
