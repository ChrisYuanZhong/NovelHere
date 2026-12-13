import Foundation
import Testing
@testable import ListeningCoordinator

/// Who gives way at the gate when a read awaited inside it lasts (decision 121: a chapter
/// has no time limit): a read nobody waits to hear anything from gives way to any work that
/// asks it to; a read the listener waits for gives way only to urgent work, and work that
/// asks for less (`CommandGate.runUnlessListenerWaits`: the reader's rest, a question about
/// the place) leaves the queue instead of waiting with it without a bound.
@MainActor @Suite(.timeLimit(.minutes(1))) struct CommandGateTests {
    /// A read that ends only when canceled, and says that it was.
    private func endlessRead() -> Task<Bool, Never> {
        Task {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            return true
        }
    }

    private func waitFor(_ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !condition(), clock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
    }

    @MainActor private final class Seen {
        var readBegan = false
        var turnedAway: Bool?
    }

    /// Work that only overtakes unwaited reads arrives behind a read the listener waits
    /// for: it is turned away after the read's grace, not run, and the read goes on.
    @Test func workBehindAReadTheListenerWaitsForIsTurnedAway() async {
        let gate = CommandGate()
        let read = endlessRead()
        let seen = Seen()
        let holder = Task {
            await gate.run {
                seen.readBegan = true
                return await gate.value(of: read, givingWayAfter: .milliseconds(20), isWaitedFor: true)
            }
        }
        await waitFor { seen.readBegan }
        let work = Task {
            let ran: Bool? = await gate.runUnlessListenerWaits { true }
            seen.turnedAway = ran == nil
        }
        await waitFor { seen.turnedAway != nil }
        #expect(seen.turnedAway == true)
        #expect(!read.isCancelled)
        // Urgent work still ends the read, and nothing is left in the queue.
        await gate.run(urgency: .urgent) {}
        #expect(read.isCancelled)
        _ = await holder.value
        await work.value
        #expect(gate.isIdle)
    }

    /// The work was already waiting when the listener began to wait for the read: it is
    /// turned away as well, once the grace is over.
    @Test func workWaitingWhenTheReadBecomesWaitedForIsTurnedAway() async {
        let gate = CommandGate()
        let read = endlessRead()
        let seen = Seen()
        let holder = Task {
            await gate.run {
                seen.readBegan = true
                return await gate.value(of: read, givingWayAfter: .milliseconds(300), isWaitedFor: false)
            }
        }
        await waitFor { seen.readBegan }
        let work = Task {
            let ran: Bool? = await gate.runUnlessListenerWaits { true }
            seen.turnedAway = ran == nil
        }
        // The work is at the gate; then somebody starts to wait for the read.
        await waitFor { !gate.isIdle }
        try? await Task.sleep(for: .milliseconds(20))
        gate.readBecameWaitedFor()
        await waitFor { seen.turnedAway != nil }
        #expect(seen.turnedAway == true)
        #expect(!read.isCancelled)
        read.cancel()
        _ = await holder.value
        await work.value
        #expect(gate.isIdle)
    }

    /// A read nobody waits for gives way to that work, which then runs.
    @Test func anUnwaitedReadGivesWayToTheWork() async {
        let gate = CommandGate()
        let read = endlessRead()
        let seen = Seen()
        let holder = Task {
            await gate.run {
                seen.readBegan = true
                return await gate.value(of: read, givingWayAfter: .milliseconds(20), isWaitedFor: false)
            }
        }
        await waitFor { seen.readBegan }
        let ran: Bool? = await gate.runUnlessListenerWaits { true }
        #expect(ran == true)
        #expect(read.isCancelled)
        #expect(!gate.readGaveWayToListener)
        _ = await holder.value
        #expect(gate.isIdle)
    }

    /// A read that ends before its grace turns nothing away: the work has its turn.
    @Test func aReadThatComesInTimeTurnsNothingAway() async {
        let gate = CommandGate()
        let read = Task { () -> Bool in
            try? await Task.sleep(for: .milliseconds(50))
            return true
        }
        let seen = Seen()
        let holder = Task {
            await gate.run {
                seen.readBegan = true
                return await gate.value(of: read, givingWayAfter: .seconds(600), isWaitedFor: true)
            }
        }
        await waitFor { seen.readBegan }
        let ran: Bool? = await gate.runUnlessListenerWaits { true }
        #expect(ran == true)
        _ = await holder.value
        #expect(gate.isIdle)
    }
}
