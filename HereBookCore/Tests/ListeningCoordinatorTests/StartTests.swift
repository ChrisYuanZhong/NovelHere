import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
@testable import ListeningCoordinator

/// What `start` waits for at launch (PLAN 8: a cold start does not wait for what only play
/// needs): not for the renderer's graph, which play builds itself if it is not ready.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StartTests {
    /// Starts the coordinator with the renderer's prepare held. True when `start` returned
    /// while it was held; when it did not, the prepare is let go so the test ends.
    func startWithPrepareHeld(_ harness: Harness) async -> Bool {
        harness.renderer.holdPrepare()
        let returned = Mutex(false)
        let starting = Task {
            await harness.coordinator.start()
            returned.withLock { $0 = true }
        }
        for _ in 0..<10_000 where !returned.withLock({ $0 }) { await Task.yield() }
        let didReturn = returned.withLock { $0 }
        if !didReturn {
            harness.renderer.releasePrepare()
            await starting.value
        }
        return didReturn
    }

    @Test func startDoesNotWaitForTheRendererToPrepare() async throws {
        let harness = Harness()
        try #require(await startWithPrepareHeld(harness))
        #expect(!harness.renderer.calls.contains(.prepare))
        // The book opens meanwhile.
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settleGate()
        #expect(harness.coordinator.snapshot.state == .paused)
        harness.renderer.releasePrepare()
        await harness.settle()
        #expect(harness.renderer.calls.filter { $0 == .prepare }.count == 1)
    }

    /// A play that comes before the background build finishes builds the graph itself and
    /// plays.
    @Test func aPlayBeforeThePrepareHasFinishedPrepares() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        try #require(await startWithPrepareHeld(harness))
        await harness.coordinator.handleSchedulerEvent(.link(Fixture.healthy))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        while harness.renderer.heldPrepares == 0 { await Task.yield() }
        let playing = Task { try await harness.coordinator.play() }
        while harness.renderer.heldPrepares < 2 { await Task.yield() }
        harness.renderer.releasePrepare()
        #expect(try await playing.value == .cloudAudio)
        await harness.settle()
        let calls = harness.renderer.calls
        let play = try #require(calls.firstIndex(of: .play))
        #expect(calls[..<play].contains(.prepare))
        #expect(harness.coordinator.snapshot.state != .paused)
    }
}
