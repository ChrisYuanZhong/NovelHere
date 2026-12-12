import Foundation
import SwiftUI
import Testing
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
