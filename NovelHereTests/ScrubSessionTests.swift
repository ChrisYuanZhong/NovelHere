import CoreGraphics
import Foundation
import Testing
@testable import NovelHere
import ReaderLayout

/// One scrub as a pure reducer (design.md §1.7): following stops once on the first move, the
/// haptics' kinds and their thinning, ending once, and spans that grow or arrive late.
struct ScrubSessionTests {
    static let bar = ScrubBar(minX: 0, maxX: 393, track: 361)
    static let center: CGFloat = 196.5

    static func pages(chapter: Int = 4, count: Int, known: Int? = nil, shown index: Int) -> ScrubSpan {
        let pages = (0..<(known ?? count)).map { Page(range: ($0 * 100)..<(($0 + 1) * 100)) }
        return .pages(
            chapter: chapter, pagination: Pagination(pages: pages, chapterLength: count * 100),
            shown: (index * 100)..<((index + 1) * 100))
    }

    /// A session opened with the finger at the center, which a move to the same x leaves
    /// still.
    static func anchored(_ span: ScrubSpan) -> ScrubSession {
        var session = ScrubSession.begin(span: span, fingerX: center, bar: bar)
        #expect(session.move(toX: center, now: 0) == [])
        return session
    }

    @Test func beginningPlaysTheBeganFeedback() {
        let previous = ScrubFeedback()
        let session = ScrubSession.begin(span: Self.pages(count: 40, shown: 10), fingerX: Self.center, bar: Self.bar, after: previous)
        #expect(session.feedback.kind == .began)
        #expect(session.feedback.serial == previous.serial + 1)
        #expect(session.display.label == "11 / 40")
    }

    @Test func theFirstChangeStopsFollowingOnceBeforeItsScrub() {
        var session = Self.anchored(Self.pages(count: 40, shown: 10))
        // A still finger, and travel within the hysteresis: nothing.
        #expect(session.move(toX: Self.center, now: 0.01) == [])
        #expect(session.move(toX: Self.center + 1, now: 0.02) == [])
        let step = CGFloat(1 / session.tracker!.gain)
        #expect(session.move(toX: Self.center + step, now: 0.1) == [.stopFollowing, .scrub(to: 11)])
        #expect(session.move(toX: Self.center + 2 * step, now: 0.2) == [.scrub(to: 12)])
        #expect(session.hasMoved)
    }

    /// A drag opens the session at its touch-down x (requests-4 decision 28): the first
    /// move counts the whole travel since then, with the gain of the touch-down's room.
    @Test func theTravelSinceTheTouchDownCounts() {
        let touchDown = Self.center - 2
        var session = ScrubSession.begin(span: Self.pages(count: 40, shown: 10), fingerX: touchDown, bar: Self.bar)
        #expect(session.tracker?.lastX == touchDown)
        let gain = ScrubTracker.gain(upperBound: 39, start: 10, room: Self.bar.room(atX: touchDown))
        #expect(session.tracker?.gain == gain)
        let effects = session.move(toX: touchDown + CGFloat(2 / gain), now: 0.1)
        #expect(effects == [.stopFollowing, .scrub(to: 12)])
        #expect(session.tracker?.lastX == touchDown + CGFloat(2 / gain))
    }

    /// The transition's haptic counts as a tick: a step within 40 ms of it changes the page
    /// without a tick of its own; the next one after that ticks.
    @Test func aStepRightAfterTheTransitionGivesNoTick() {
        var session = ScrubSession.begin(span: Self.pages(count: 40, shown: 10), fingerX: Self.center, bar: Self.bar, now: 1)
        let step = CGFloat(1 / session.tracker!.gain)
        #expect(session.move(toX: Self.center + step, now: 1.01) == [.stopFollowing, .scrub(to: 11)])
        #expect(session.feedback.kind == .began)
        _ = session.move(toX: Self.center + 2 * step, now: 1.05)
        #expect(session.feedback.kind == .step)
    }

    /// H1 plays at the transition either way (requests-4 decision 28): when the bar sees the
    /// opening and an arrival in one change, the opening's haptic is the one played.
    @Test func theTransitionsHapticWinsWhenSeenTogether() {
        let previous = ScrubFeedback()
        var session = ScrubSession.begin(span: Self.pages(count: 40, shown: 1), fingerX: Self.center, bar: Self.bar, after: previous, now: 1)
        _ = session.move(toX: Self.center - 30, now: 1.008)
        #expect(session.feedback.kind == .start)
        #expect(ScrubFeedback.kindToPlay(from: previous, to: session.feedback) == .began)
        // Seen one change at a time, each plays its own.
        var opened = previous
        opened.play(.began)
        #expect(ScrubFeedback.kindToPlay(from: previous, to: opened) == .began)
        #expect(ScrubFeedback.kindToPlay(from: opened, to: session.feedback) == .start)
    }

    @Test func aHoldWithoutMovementNeverStopsFollowing() {
        var session = Self.anchored(Self.pages(count: 40, shown: 10))
        for _ in 0..<5 { #expect(session.move(toX: Self.center, now: 0.1) == []) }
        #expect(session.end() == [.end(moved: false)])
    }

    @Test func feedbackMapsStepsAndEnds() {
        var session = Self.anchored(Self.pages(count: 40, shown: 10))
        let step = CGFloat(1 / session.tracker!.gain)
        _ = session.move(toX: Self.center + step, now: 1)
        #expect(session.feedback.kind == .step)
        _ = session.move(toX: Self.center + 500, now: 2)
        #expect(session.feedback.kind == .end)
        _ = session.move(toX: -500, now: 3)
        #expect(session.feedback.kind == .start)
    }

    @Test func ticksAreThinnedButPagesStillAdvance() {
        // 300 pages: every point of travel is more than a page.
        var session = Self.anchored(Self.pages(count: 300, shown: 100))
        var ticks = 0
        var serial = session.feedback.serial
        var scrubs = 0
        var lastPage = 100
        for event in 1...20 {
            let effects = session.move(toX: Self.center + CGFloat(event), now: Double(event) * 0.01)
            if session.feedback.serial != serial {
                ticks += 1
                serial = session.feedback.serial
            }
            // The text always gets the latest page (a step may wait an event for the
            // hysteresis, then catch up).
            guard case .scrub(let page)? = effects.last else { continue }
            scrubs += 1
            #expect(Int(page) > lastPage)
            #expect(Int(page) == session.tracker?.page)
            lastPage = Int(page)
        }
        #expect(scrubs >= 15)
        #expect(lastPage >= 120)
        // 200 ms of steps 10 ms apart: one tick per 40 ms at most.
        #expect(ticks <= 6)
        #expect(ticks >= 4)
    }

    @Test func anEndRightAfterATickStillBumps() {
        var session = Self.anchored(Self.pages(count: 40, shown: 37))
        let step = CGFloat(1 / session.tracker!.gain)
        _ = session.move(toX: Self.center + step, now: 1.000)
        #expect(session.feedback.kind == .step)
        let serial = session.feedback.serial
        _ = session.move(toX: Self.center + 4 * step, now: 1.005)
        #expect(session.feedback.kind == .end)
        #expect(session.feedback.serial == serial + 1)
    }

    @Test func endingHappensOnce() {
        var session = Self.anchored(Self.pages(count: 40, shown: 10))
        let step = CGFloat(1 / session.tracker!.gain)
        _ = session.move(toX: Self.center + step, now: 0.1)
        #expect(session.end() == [.end(moved: true)])
        #expect(session.end() == [])
        #expect(session.move(toX: Self.center + 3 * step, now: 0.2) == [])
    }

    @Test func aFirstKnownPositionStartsTrackingWhereTheFingerIs() {
        // Pages around an anchor: "… / …", no dot, travel discarded.
        let unknown = ScrubSpan.pages(
            chapter: 4, pagination: Pagination(pages: [Page(range: 500..<600), Page(range: 600..<700)], chapterLength: 4_000),
            shown: 500..<600)
        var session = ScrubSession.begin(span: unknown, fingerX: Self.center, bar: Self.bar)
        #expect(session.tracker == nil)
        #expect(session.display.dotFraction == nil)
        #expect(session.display.label == "… / …")
        #expect(session.move(toX: 250, now: 0.1) == [])
        // The pages before are laid out: the number is known, tracking starts at x = 250.
        #expect(session.spanChanged(Self.pages(count: 40, known: 20, shown: 5)) == [])
        #expect(session.tracker?.lastX == 250)
        #expect(session.tracker?.value == 5)
        #expect(session.display.dotFraction != nil)
        // The next move is measured from 250, not from the capsule's center.
        let step = CGFloat(1 / session.tracker!.gain)
        #expect(session.move(toX: 250 + step, now: 0.2) == [.stopFollowing, .scrub(to: 6)])
    }

    @Test func aGrowingSpanKeepsTheValue() {
        var session = Self.anchored(Self.pages(count: 40, known: 20, shown: 10))
        let step = CGFloat(1 / session.tracker!.gain)
        _ = session.move(toX: Self.center + step, now: 0.1)
        #expect(session.tracker?.value == 11)
        _ = session.spanChanged(Self.pages(count: 40, shown: 10))
        #expect(session.tracker?.value == 11)
        #expect(session.tracker?.reachable == 39)
        #expect(session.display.label == "12 / 40")
    }

    @Test func aSpanOfAnotherChapterIsIgnored() {
        var session = Self.anchored(Self.pages(chapter: 4, count: 40, known: 20, shown: 10))
        #expect(session.spanChanged(Self.pages(chapter: 5, count: 40, shown: 2)) == [])
        #expect(session.span.chapterIndex == 4)
        #expect(session.tracker?.reachable == 19)
    }

    @Test func scrollLabelsFollowTheDotOnlyWhileTheColumnIsComplete() {
        let complete = ScrubSpan.fraction(chapter: 1, position: 0.2, fits: false, shownFraction: 0.2, startIsFinal: true, endIsFinal: true)
        var session = Self.anchored(complete)
        _ = session.move(toX: Self.center + 36.1, now: 0.1)
        #expect(session.display.label == ScrubSpan.percent(session.tracker!.value))
        // While the column is incomplete the label is the text's share as last reported.
        let partial = ScrubSpan.fraction(chapter: 1, position: 0.2, fits: false, shownFraction: 0.63, startIsFinal: false, endIsFinal: true)
        var other = Self.anchored(partial)
        _ = other.move(toX: Self.center + 10, now: 0.1)
        #expect(other.display.label == ScrubSpan.percent(0.63))
        // A fraction scrub scrubs to the value itself.
        var third = Self.anchored(complete)
        let effects = third.move(toX: Self.center + 10, now: 0.1)
        #expect(effects.first == .stopFollowing)
        if case .scrub(let fraction)? = effects.last { #expect(fraction > 0.2) } else { Issue.record("no scrub") }
    }
}
