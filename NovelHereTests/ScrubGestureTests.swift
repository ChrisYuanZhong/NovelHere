import CoreGraphics
import Foundation
import Testing
@testable import NovelHere

/// The capsule's touch (requests-4 decision 28): a tap stays the buttons', a 100 ms hold
/// opens the scrubber where the finger is, a sideways drag past the slop opens it at once
/// with its travel since touch-down counted, and an up-or-down drag never scrubs.
struct ScrubGestureTests {
    static let down = CGPoint(x: 196.5, y: 820)

    /// The touch going down: the first drag event, at the touch-down point.
    static func touchedDown() -> (ScrubGesture, touch: Int) {
        var gesture = ScrubGesture()
        let actions = gesture.changed(to: down, from: down)
        guard case .startHoldTimer(let touch)? = actions.first, actions.count == 1 else {
            Issue.record("touch-down gave \(actions)")
            return (gesture, 0)
        }
        #expect(gesture.phase == .pressing)
        return (gesture, touch)
    }

    static func at(_ dx: CGFloat, _ dy: CGFloat = 0) -> CGPoint {
        CGPoint(x: down.x + dx, y: down.y + dy)
    }

    @Test func aTapStaysTheButtons() {
        var (gesture, touch) = Self.touchedDown()
        // A little jitter within the slop decides nothing.
        #expect(gesture.changed(to: Self.at(3, -2), from: Self.down) == [])
        #expect(gesture.phase == .pressing)
        // Lifted before 100 ms: no scrub to end, so the button's tap acts.
        #expect(gesture.ended() == [])
        #expect(gesture.phase == .idle)
        // The clock the tap started runs out afterward: nothing.
        #expect(gesture.holdElapsed(touch: touch) == [])
        #expect(gesture.phase == .idle)
    }

    @Test func aHundredMillisecondHoldOpensWhereTheFingerIs() {
        #expect(ScrubGesture.holdDuration == .milliseconds(100))
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(4, 1), from: Self.down) == [])
        // The jitter before the hold is dropped: the scrubber opens at the finger.
        #expect(gesture.holdElapsed(touch: touch) == [.begin(atX: Self.down.x + 4)])
        #expect(gesture.phase == .scrubbing)
        // Only once.
        #expect(gesture.holdElapsed(touch: touch) == [])
        // Lifting without a move ends it (and the bar swallows the buttons' tap).
        #expect(gesture.ended() == [.end])
        #expect(gesture.ended() == [])
    }

    @Test func anEarlySidewaysDragOpensAtOnceFromTheTouchDown() {
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(6, 1), from: Self.down) == [])
        // Past the slop, mainly sideways, before 100 ms: open at the touch-down x and move
        // to the finger in the same event, so the first 12 points are not lost.
        #expect(gesture.changed(to: Self.at(12, 3), from: Self.down) == [.begin(atX: Self.down.x), .move(toX: Self.down.x + 12)])
        #expect(gesture.phase == .scrubbing)
        // The clock running out later opens nothing more.
        #expect(gesture.holdElapsed(touch: touch) == [])
        #expect(gesture.changed(to: Self.at(30, 8), from: Self.down) == [.move(toX: Self.down.x + 30)])
        #expect(gesture.ended() == [.end])
    }

    @Test func leftwardDragsOpenToo() {
        var (gesture, _) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(-11), from: Self.down) == [.begin(atX: Self.down.x), .move(toX: Self.down.x - 11)])
    }

    @Test func aDragAfterTheHoldScrubs() {
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.holdElapsed(touch: touch) == [.begin(atX: Self.down.x)])
        // Every move now drives the scrubber, whatever its size, and once it has traveled
        // whatever its direction (a first move mainly up pulls the player instead,
        // `aSlowUpDragAfterTheHoldStillPulls`).
        #expect(gesture.changed(to: Self.at(2), from: Self.down) == [.move(toX: Self.down.x + 2)])
        #expect(gesture.changed(to: Self.at(12, 2), from: Self.down) == [.move(toX: Self.down.x + 12)])
        #expect(gesture.changed(to: Self.at(12, -40), from: Self.down) == [.move(toX: Self.down.x + 12)])
        #expect(gesture.changed(to: Self.at(-80, -40), from: Self.down) == [.move(toX: Self.down.x - 80)])
        // An event that did not move adds nothing.
        #expect(gesture.changed(to: Self.at(-80, -40), from: Self.down) == [])
        #expect(gesture.ended() == [.end])
    }

    /// A drag mainly up pulls the full player (decision 82): never a scrub, whatever comes
    /// after; the lift lets it go, a cancellation too.
    @Test func anUpDragPullsThePlayer() {
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(4, -11), from: Self.down) == [.pullBegin(dy: -11)])
        #expect(gesture.phase == .pulling)
        // Neither the clock nor a later sideways move makes it a scrub.
        #expect(gesture.holdElapsed(touch: touch) == [])
        #expect(gesture.changed(to: Self.at(80, -40), from: Self.down) == [.pullMove(dy: -40)])
        // Back down past the touch-down: still the pull's.
        #expect(gesture.changed(to: Self.at(80, 20), from: Self.down) == [.pullMove(dy: 20)])
        // An event that did not move adds nothing.
        #expect(gesture.changed(to: Self.at(80, 20), from: Self.down) == [])
        #expect(gesture.ended(at: 1) == [.pullEnd(lifted: true)])
        #expect(gesture.phase == .idle)
        #expect(gesture.ended() == [])

        (gesture, _) = Self.touchedDown()
        _ = gesture.changed(to: Self.at(0, -30), from: Self.down)
        #expect(gesture.ended() == [.pullEnd(lifted: false)])
    }

    /// A slow start the hold opened the scrubber for still pulls once it leaves mainly up,
    /// before any travel; after travel, or sideways, it stays a scrub.
    @Test func aSlowUpDragAfterTheHoldStillPulls() {
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(1, -4), from: Self.down) == [])
        #expect(gesture.holdElapsed(touch: touch) == [.begin(atX: Self.down.x + 1)])
        #expect(gesture.changed(to: Self.at(2, -8), from: Self.down) == [.move(toX: Self.down.x + 2)])
        #expect(gesture.changed(to: Self.at(3, -12), from: Self.down) == [.end, .pullBegin(dy: -12)])
        #expect(gesture.phase == .pulling)
        #expect(gesture.changed(to: Self.at(3, -60), from: Self.down) == [.pullMove(dy: -60)])
        #expect(gesture.ended(at: 1) == [.pullEnd(lifted: true)])

        (gesture, touch) = Self.touchedDown()
        _ = gesture.holdElapsed(touch: touch)
        #expect(gesture.changed(to: Self.at(30, -2), from: Self.down) == [.move(toX: Self.down.x + 30)])
        // Traveled sideways first: an up move now only scrubs.
        #expect(gesture.changed(to: Self.at(30, -60), from: Self.down) == [.move(toX: Self.down.x + 30)])
        #expect(gesture.phase == .scrubbing)
    }

    @Test func aDownDragNeverScrubs() {
        var (gesture, touch) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(4, 11), from: Self.down) == [])
        #expect(gesture.phase == .declined)
        // Neither the clock nor a later sideways move takes the touch back.
        #expect(gesture.holdElapsed(touch: touch) == [])
        #expect(gesture.changed(to: Self.at(80, 11), from: Self.down) == [])
        #expect(gesture.ended() == [])
        #expect(gesture.phase == .idle)
    }

    /// A diagonal exactly at 45° is not mainly sideways.
    @Test func aDiagonalIsNotSideways() {
        var (gesture, _) = Self.touchedDown()
        #expect(gesture.changed(to: Self.at(8, 8), from: Self.down) == [])
        #expect(gesture.phase == .declined)
    }

    /// A first event that already traveled (one that came late) is decided at once.
    @Test func aLateFirstEventIsDecidedAtOnce() {
        var gesture = ScrubGesture()
        let actions = gesture.changed(to: Self.at(15), from: Self.down)
        #expect(actions == [.startHoldTimer(touch: 1), .begin(atX: Self.down.x), .move(toX: Self.down.x + 15)])
    }

    /// A tap's clock still running when the next touch goes down opens nothing for it.
    @Test func aClockFromAnEarlierTouchDoesNothing() {
        var (gesture, first) = Self.touchedDown()
        #expect(gesture.ended() == [])
        let actions = gesture.changed(to: Self.down, from: Self.down)
        #expect(actions == [.startHoldTimer(touch: first + 1)])
        #expect(gesture.holdElapsed(touch: first) == [])
        #expect(gesture.phase == .pressing)
        #expect(gesture.holdElapsed(touch: first + 1) == [.begin(atX: Self.down.x)])
    }

    /// The gesture driving a session end to end: an early drag opens the scrubber and its
    /// first move already steps the text by the travel since touch-down, with the
    /// transition's haptic (H1) the one played.
    @Test func anEarlyDragStepsTheTextFromItsFirstMove() {
        let span = ScrubSessionTests.pages(count: 40, shown: 10)
        let bar = ScrubSessionTests.bar
        var (gesture, _) = Self.touchedDown()
        let actions = gesture.changed(to: Self.at(12), from: Self.down)
        guard case .begin(let x)? = actions.first, case .move(let to)? = actions.last else {
            Issue.record("no begin and move: \(actions)")
            return
        }
        let previous = ScrubFeedback()
        var session = ScrubSession.begin(span: span, fingerX: x, bar: bar, after: previous, now: 10)
        let gain = session.tracker!.gain
        let effects = session.move(toX: to, now: 10.008)
        #expect(abs(session.tracker!.value - (10 + 12 * gain)) < 1e-9)
        let page = Int((10 + 12 * gain).rounded())
        #expect(page > 10)
        #expect(effects == [.stopFollowing, .scrub(to: Double(page))])
        // The step came 8 ms after the transition: no tick of its own, and the bar plays H1.
        #expect(session.feedback.kind == .began)
        #expect(ScrubFeedback.kindToPlay(from: previous, to: session.feedback) == .began)
    }

    /// The gesture driving a session: a hold opens it without moving the text, so
    /// following stays on until the finger moves.
    @Test func aHoldThenADragMovesFromWhereTheHoldWas() {
        let span = ScrubSessionTests.pages(count: 40, shown: 10)
        var (gesture, touch) = Self.touchedDown()
        _ = gesture.changed(to: Self.at(5), from: Self.down)
        guard case .begin(let x)? = gesture.holdElapsed(touch: touch).first else {
            Issue.record("the hold opened nothing")
            return
        }
        var session = ScrubSession.begin(span: span, fingerX: x, bar: ScrubSessionTests.bar, now: 0)
        #expect(session.tracker?.lastX == Self.down.x + 5)
        let step = CGFloat(1 / session.tracker!.gain)
        guard case .move(let to)? = gesture.changed(to: Self.at(5 + step), from: Self.down).first else {
            Issue.record("no move")
            return
        }
        #expect(session.move(toX: to, now: 0.2) == [.stopFollowing, .scrub(to: 11)])
        #expect(session.feedback.kind == .step)
    }

    // MARK: A firm tap (review: a 120–150 ms tap must still play, pause or open the player)

    /// A touch-down at `time` seconds.
    static func touchedDown(at time: TimeInterval) -> (ScrubGesture, touch: Int) {
        var gesture = ScrubGesture()
        guard case .startHoldTimer(let touch)? = gesture.changed(to: down, from: down, at: time).first else {
            Issue.record("no clock")
            return (gesture, 0)
        }
        return (gesture, touch)
    }

    @Test func aFirmTapAfterTheHoldIsStillATap() {
        var (gesture, touch) = Self.touchedDown(at: 100)
        #expect(gesture.changed(to: Self.at(2, 1), from: Self.down, at: 100.06) == [])
        #expect(gesture.holdElapsed(touch: touch) == [.begin(atX: Self.down.x + 2)])
        // Jitter after the hold, within the slop, is no travel.
        #expect(gesture.changed(to: Self.at(4, 1), from: Self.down, at: 100.12) == [.move(toX: Self.down.x + 4)])
        // Lifted 150 ms after the touch-down: the scrubber closes and the button under the
        // touch-down taps.
        #expect(gesture.ended(at: 100.15) == [.end, .tap(atX: Self.down.x)])
        #expect(gesture.phase == .idle)
        #expect(gesture.ended(at: 100.2) == [])
    }

    @Test func aLiftAtTheGraceIsATapAndAfterItAHold() {
        var (gesture, touch) = Self.touchedDown(at: 10)
        _ = gesture.holdElapsed(touch: touch)
        #expect(gesture.ended(at: 10 + ScrubGesture.tapGrace) == [.end, .tap(atX: Self.down.x)])
        var (held, second) = Self.touchedDown(at: 20)
        _ = held.holdElapsed(touch: second)
        #expect(held.ended(at: 20.4) == [.end])
    }

    @Test func aHoldThatTraveledIsNoTapEvenIfQuick() {
        var (gesture, touch) = Self.touchedDown(at: 0)
        _ = gesture.holdElapsed(touch: touch)
        _ = gesture.changed(to: Self.at(14), from: Self.down, at: 0.15)
        _ = gesture.changed(to: Self.at(2), from: Self.down, at: 0.18)
        // Back near the touch-down, but it went past the slop: a scrub.
        #expect(gesture.ended(at: 0.2) == [.end])
    }

    @Test func aDragOpenedScrubIsNoTap() {
        var (gesture, _) = Self.touchedDown(at: 0)
        _ = gesture.changed(to: Self.at(12), from: Self.down, at: 0.05)
        _ = gesture.changed(to: Self.at(0), from: Self.down, at: 0.1)
        #expect(gesture.ended(at: 0.12) == [.end])
    }

    @Test func aCanceledTouchIsNoTap() {
        var (gesture, touch) = Self.touchedDown(at: 0)
        _ = gesture.holdElapsed(touch: touch)
        #expect(gesture.ended() == [.end])
    }

    @Test func eachTouchStartsItsOwnRecord() {
        var (gesture, touch) = Self.touchedDown(at: 0)
        _ = gesture.holdElapsed(touch: touch)
        _ = gesture.changed(to: Self.at(30), from: Self.down, at: 0.1)
        #expect(gesture.ended(at: 0.15) == [.end])
        // The next touch is a firm tap of its own.
        guard case .startHoldTimer(let next)? = gesture.changed(to: Self.down, from: Self.down, at: 5).first else {
            Issue.record("no clock")
            return
        }
        _ = gesture.holdElapsed(touch: next)
        #expect(gesture.ended(at: 5.2) == [.end, .tap(atX: Self.down.x)])
    }
}
