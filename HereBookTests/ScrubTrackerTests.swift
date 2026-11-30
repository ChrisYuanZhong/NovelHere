import CoreGraphics
import Foundation
import Testing
@testable import HereBook

/// The scrubber's tracking math (design.md §1.7): relative travel, the gain that reaches both
/// ends, overshoot dropped, the continuous dot over stepping pages, and the events.
struct ScrubTrackerTests {
    /// A 393-point bar edge to edge with a 361-point line, held at its center.
    static let bar = ScrubBar(minX: 0, maxX: 393, track: 361)
    static let center: CGFloat = 196.5

    static func pages(start: Double, count: Int, known: Int? = nil, atX x: CGFloat = center) -> ScrubTracker {
        let last = Double(count - 1)
        return ScrubTracker(
            unit: .pages, start: start, upperBound: last, reachable: Double((known ?? count) - 1), startIsFinal: true,
            endIsFinal: known == nil, room: bar.room(atX: x), anchoredAt: x)
    }

    static func fraction(start: Double, upperBound: Double = 1, atX x: CGFloat = center) -> ScrubTracker {
        ScrubTracker(
            unit: .fraction, start: start, upperBound: upperBound, reachable: upperBound, startIsFinal: true,
            endIsFinal: true, room: bar.room(atX: x), anchoredAt: x)
    }

    @Test func nearTheMiddleTheDotMovesOneToOneOnTheLine() {
        var tracker = Self.fraction(start: 0.5)
        #expect(abs(tracker.gain - 1 / 361) < 1e-9)
        _ = tracker.move(toX: Self.center + 10)
        #expect(abs(tracker.dotFraction - (0.5 + 10.0 / 361)) < 1e-9)
    }

    @Test func fromTheCenterBothEndsCanBeReached() {
        // Page 1 of 40: the end is reached within the finger's room on the trailing side.
        var paged = Self.pages(start: 0, count: 40)
        #expect(paged.move(toX: 393 - 8) == .reachedEnd)
        #expect(paged.value == 39)
        // 50%: both ends.
        var forward = Self.fraction(start: 0.5)
        #expect(forward.move(toX: 393 - 8) == .reachedEnd)
        #expect(forward.value == 1)
        var back = Self.fraction(start: 0.5)
        #expect(back.move(toX: 8) == .reachedStart)
        #expect(back.value == 0)
    }

    @Test func travelPastAnEndIsLostSoReversingMovesAtOnce() {
        var tracker = Self.pages(start: 20, count: 40)
        _ = tracker.move(toX: Self.center + 300)
        #expect(tracker.value == 39)
        let dot = tracker.dotFraction
        _ = tracker.move(toX: Self.center + 299)
        #expect(tracker.value < 39)
        #expect(tracker.dotFraction < dot)
    }

    @Test func inShortChaptersTheDotMovesAtOnceAndThePageAfterHalfAPage() {
        for count in [2, 5] {
            var tracker = Self.pages(start: 0, count: count)
            #expect(tracker.move(toX: Self.center + 300) == .reachedEnd)
            #expect(tracker.page == count - 1)
            // One point back: the dot leaves the end, the page stays.
            let end = Self.center + 300
            _ = tracker.move(toX: end - 1)
            #expect(tracker.dotFraction < 1)
            #expect(tracker.page == count - 1)
            // The page steps back after about half a page of travel, not before.
            let halfPage = 0.5 / tracker.gain
            _ = tracker.move(toX: end - CGFloat(halfPage) + 2)
            #expect(tracker.page == count - 1)
            // The hysteresis adds at most 4 points.
            _ = tracker.move(toX: end - CGFloat(halfPage) - 5)
            #expect(tracker.page == count - 2)
        }
        // In a 2-page chapter held at the center that is about 94 points (half the room).
        let twoPages = Self.pages(start: 0, count: 2)
        #expect(abs(0.5 / twoPages.gain - 94.25) < 0.01)
    }

    @Test func backAndForthWithinTheHysteresisGivesNoStep() {
        var tracker = Self.pages(start: 10, count: 40)
        #expect(tracker.hysteresis <= 0.1)
        #expect(tracker.hysteresis <= 4 * tracker.gain)
        let threshold = 0.5 + tracker.hysteresis
        func x(forValue value: Double) -> CGFloat { Self.center + CGFloat((value - 10) / tracker.gain) }
        #expect(tracker.move(toX: x(forValue: 10 + threshold - 0.02)) == nil)
        #expect(tracker.move(toX: x(forValue: 10 + 0.45)) == nil)
        #expect(tracker.move(toX: x(forValue: 10 + threshold - 0.01)) == nil)
        #expect(tracker.page == 10)
        #expect(tracker.move(toX: x(forValue: 10 + threshold + 0.01)) == .step(11))
    }

    @Test func eventsComeOnArrivalOnly() {
        // At an end at the hold: pushing further sends nothing.
        var atEnd = Self.pages(start: 39, count: 40)
        #expect(atEnd.move(toX: Self.center + 50) == nil)
        // A step per page change.
        var tracker = Self.pages(start: 10, count: 40)
        let step = CGFloat(1 / tracker.gain)
        #expect(tracker.move(toX: Self.center + step) == .step(11))
        #expect(tracker.move(toX: Self.center + 2 * step) == .step(12))
        // The end once, then nothing while pushing on.
        #expect(tracker.move(toX: Self.center + 500) == .reachedEnd)
        #expect(tracker.move(toX: Self.center + 520) == nil)
        // Back to the start.
        #expect(tracker.move(toX: -500) == .reachedStart)
    }

    @Test func aSoftEndGivesNoBump() {
        // 20 of an estimated 40 pages known: the value stops at page 19 with a step, not an end.
        var tracker = Self.pages(start: 10, count: 40, known: 20)
        var events: [ScrubTracker.Event] = []
        for x in stride(from: Self.center, through: Self.center + 400, by: 1) {
            if let event = tracker.move(toX: x) { events.append(event) }
        }
        #expect(tracker.value == 19)
        #expect(!events.contains(.reachedEnd))
        #expect(events.last == .step(19))
    }

    @Test func incompletePagesClampTheValueButScaleTheDotByTheEstimate() {
        var tracker = Self.pages(start: 10, count: 40, known: 20)
        _ = tracker.move(toX: Self.center + 400)
        #expect(tracker.value == 19)
        #expect(abs(tracker.dotFraction - 19.0 / 39) < 1e-9)
        // More pages arrive: the value stays, the limit grows.
        tracker.setBounds(upperBound: 41, reachable: 35, endIsFinal: false, room: Self.bar.room(atX: Self.center + 100))
        #expect(tracker.value == 19)
        #expect(tracker.reachable == 35)
        #expect(abs(tracker.dotFraction - 19.0 / 41) < 1e-9)
    }

    @Test func aOnePageChapterNeverMoves() {
        var tracker = Self.pages(start: 0, count: 1)
        #expect(tracker.move(toX: Self.center + 100) == nil)
        #expect(tracker.move(toX: Self.center - 100) == nil)
        #expect(tracker.value == 0)
        #expect(tracker.dotFraction == 1)
        var fits = Self.fraction(start: 0, upperBound: 0)
        #expect(fits.move(toX: Self.center + 100) == nil)
        #expect(fits.dotFraction == 1)
    }

    @Test func setValueAndRightToLeft() {
        var tracker = Self.fraction(start: 0.5)
        tracker.setValue(0.25)
        #expect(tracker.value == 0.25)
        tracker.setValue(2)
        #expect(tracker.value == 1)
        // Right to left: the finger moving left moves forward.
        var rtl = Self.fraction(start: 0.5)
        _ = rtl.move(toX: Self.center - 10, rightToLeft: true)
        #expect(rtl.value > 0.5)
        let room = ScrubBar(minX: 0, maxX: 393, track: 361, rightToLeft: true).room(atX: 100)
        let leading: CGFloat = 393 - 100 - 8
        let trailing: CGFloat = 100 - 8
        #expect(room.leading == leading)
        #expect(room.trailing == trailing)
    }

    @Test func theFirstDragEventOnlyAnchors() {
        var tracker = ScrubTracker(
            unit: .pages, start: 5, upperBound: 39, reachable: 39, startIsFinal: true, endIsFinal: true,
            room: Self.bar.room(atX: Self.center))
        #expect(tracker.move(toX: 30) == nil)
        #expect(tracker.value == 5)
        tracker.anchor(atX: 30, room: Self.bar.room(atX: 30))
        #expect(tracker.value == 5)
    }
}
