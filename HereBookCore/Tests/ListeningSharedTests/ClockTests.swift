import Foundation
import ListeningTestSupport
import Synchronization
import Testing
@testable import ListeningShared

@Suite struct ManualListeningClockTests {
    @Test func aDeadlineThatHasPassedReturnsAtOnce() async throws {
        let clock = ManualListeningClock(start: 10)
        try await clock.sleep(until: 10)
        try await clock.sleep(until: 3)
        #expect(clock.sleeperCount == 0)
        #expect(clock.now() == 10)
    }

    @Test func advanceWakesTheSleepersItReachesAndNoOthers() async throws {
        let clock = ManualListeningClock()
        let woken = Mutex<[Int]>([])
        let early = Task {
            try await clock.sleep(until: 5)
            woken.withLock { $0.append(5) }
        }
        let late = Task {
            try await clock.sleep(until: 9)
            woken.withLock { $0.append(9) }
        }
        await clock.waitForSleepers(2)
        #expect(clock.nextDeadline == 5)

        clock.advance(by: 6)
        try await early.value
        #expect(woken.withLock { $0 } == [5])
        #expect(clock.sleeperCount == 1)
        #expect(clock.nextDeadline == 9)

        #expect(clock.advanceToNextDeadline())
        try await late.value
        #expect(clock.now() == 9)
        #expect(woken.withLock { $0 } == [5, 9])
        #expect(!clock.advanceToNextDeadline())
    }

    @Test func theClockNeverGoesBack() {
        let clock = ManualListeningClock(start: 4)
        clock.advance(by: -2)
        clock.advance(by: 0)
        clock.advance(to: 1)
        #expect(clock.now() == 4)
        clock.advance(to: 7.5)
        #expect(clock.now() == 7.5)
    }

    @Test func cancelingASleeperThrowsWithoutTheClockMoving() async {
        let clock = ManualListeningClock()
        let sleeper = Task { try await clock.sleep(until: 60) }
        await clock.waitForSleepers(1)
        sleeper.cancel()
        await #expect(throws: CancellationError.self) { try await sleeper.value }
        #expect(clock.sleeperCount == 0)
        #expect(clock.now() == 0)
    }

    @Test func aTaskCanceledBeforeItSleepsDoesNotWait() async {
        let clock = ManualListeningClock()
        let sleeper = Task {
            while !Task.isCancelled { await Task.yield() }
            try await clock.sleep(until: 60)
        }
        sleeper.cancel()
        await #expect(throws: CancellationError.self) { try await sleeper.value }
        #expect(clock.sleeperCount == 0)
    }

    @Test func waitForSleepersReturnsAtOnceWhenEnoughAreAsleep() async {
        let clock = ManualListeningClock()
        await clock.waitForSleepers(0)
        let sleeper = Task { try await clock.sleep(until: 1) }
        await clock.waitForSleepers(1)
        await clock.waitForSleepers(1)
        clock.advance(by: 1)
        _ = await sleeper.result
    }
}

@Suite struct SystemListeningClockTests {
    @Test func sleepsUntilTheDeadlineOnTheMonotonicClock() async throws {
        let clock = SystemListeningClock()
        let deadline = clock.now() + 0.05
        try await clock.sleep(until: deadline)
        #expect(clock.now() >= deadline)
    }

    @Test func aCanceledSleepEndsBeforeItsDeadline() async {
        let clock = SystemListeningClock()
        let start = clock.now()
        let sleeper = Task { try await clock.sleep(until: start + 30) }
        sleeper.cancel()
        await #expect(throws: CancellationError.self) { try await sleeper.value }
        #expect(clock.now() - start < 5)
    }
}
