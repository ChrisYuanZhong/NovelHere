import Foundation
import SwiftUI
import Testing
import UIKit
@testable import NovelHere

/// The Sleep Timer button's spoken value follows the countdown (audit app-player-bugs#2):
/// the view is worked out again each time the whole minutes left change.
struct MinutesLeftScheduleTests {
    private let deadline = Date(timeIntervalSinceReferenceDate: 800_000_000.25)

    @Test func minutesLeftRoundUp() {
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline.addingTimeInterval(-30 * 60)) == 30)
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline.addingTimeInterval(-(29 * 60 + 1))) == 30)
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline.addingTimeInterval(-29 * 60)) == 29)
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline.addingTimeInterval(-1)) == 1)
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline) == 0)
        #expect(MinutesLeftSchedule.minutesLeft(until: deadline, at: deadline.addingTimeInterval(5)) == 0)
    }

    /// A held timer (decision 119) speaks its time left the same way, rounded up.
    @Test func minutesLeftOfAHeldTimerRoundUp() {
        #expect(MinutesLeftSchedule.minutesLeft(seconds: 700) == 12)
        #expect(MinutesLeftSchedule.minutesLeft(seconds: 660) == 11)
        #expect(MinutesLeftSchedule.minutesLeft(seconds: 0.5) == 1)
        #expect(MinutesLeftSchedule.minutesLeft(seconds: 0) == 0)
        #expect(NowPlayingParts.SleepTimerClock.held(secondsLeft: 61).minutesLeft(at: deadline) == 2)
        #expect(NowPlayingParts.SleepTimerClock.held(secondsLeft: 61).deadline == nil)
        #expect(NowPlayingParts.SleepTimerClock.counting(until: deadline).minutesLeft(at: deadline.addingTimeInterval(-61)) == 2)
    }

    /// A held countdown (decision 119) is written as the running one shows the same time
    /// left, so the figure doesn't jump as it holds or goes on: the whole seconds rounded up,
    /// m:ss, from an hour h:mm:ss. Both drawn: the same picture.
    @Test(arguments: [(0.5, "0:01"), (59.5, "1:00"), (699.5, "11:40"), (3599.5, "1:00:00"), (3600.5, "1:00:01")])
    func aHeldCountdownReadsAsTheRunningOne(seconds: TimeInterval, shown: String) throws {
        #expect(NowPlayingParts.SleepTimerClock.countdown(seconds) == shown)
        // The held one is drawn first: the running one shows the figure for only half a
        // second, and a renderer's first draw once took longer than that (0.53 s).
        let held = try #require(Self.picture(NowPlayingParts.SleepTimerClock.held(secondsLeft: seconds).text()))
        let now = Date.now
        let running = Text(timerInterval: now...now.addingTimeInterval(seconds), countsDown: true, showsHours: true)
        #expect(held == (try #require(Self.picture(running))))
    }

    /// ... and stands still: the same text, drawn again a second later (the label is not
    /// worked out again while the timer is held), is the same picture.
    @Test func aHeldCountdownStandsStill() async throws {
        let text = NowPlayingParts.SleepTimerClock.held(secondsLeft: 299.5).text()
        let first = try #require(Self.picture(text))
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(try #require(Self.picture(text)) == first)
    }

    private static func picture(_ text: Text) -> Data? {
        let renderer = ImageRenderer(content: text.font(.body.monospacedDigit()).padding(4).background(Color.white))
        renderer.scale = 2
        return renderer.uiImage?.pngData()
    }

    /// One entry at the start, then one at each minute's boundary, the last at the deadline;
    /// each entry's minutes left is one fewer than the one before.
    @Test func entriesFallWhereTheMinutesLeftChange() {
        let start = deadline.addingTimeInterval(-(4 * 60 + 20))
        let entries = MinutesLeftSchedule(deadline: deadline).entries(from: start, mode: .normal)
        #expect(entries.first == start)
        #expect(entries.last == deadline)
        #expect(entries.count == 6)
        #expect(entries.map { MinutesLeftSchedule.minutesLeft(until: deadline, at: $0) } == [5, 4, 3, 2, 1, 0])
        #expect(zip(entries, entries.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func noDeadlineOrAPastOneDoesNotTick() {
        let now = deadline
        #expect(MinutesLeftSchedule(deadline: nil).entries(from: now, mode: .normal) == [now])
        #expect(MinutesLeftSchedule(deadline: deadline).entries(from: now.addingTimeInterval(1), mode: .normal) == [now.addingTimeInterval(1)])
    }
}
