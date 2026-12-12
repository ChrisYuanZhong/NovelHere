import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSPlanning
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

    // MARK: - The startup trace (design-2 §2.4) and F3 (§2.6)

    @Test func aPlayIsTracedFromTheCommandToTheFirstAudio() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        harness.clock.advance(to: 101)
        _ = try await harness.coordinator.play()
        await harness.settle()
        let demand = try #require(harness.scheduler.lastDemand)
        let trace = try #require(demand.trace)
        #expect(trace.startedAt == 101)
        #expect(trace.kind == .start)
        #expect(demand.ramp == .start(anchor: harness.sentence(0, 0)))

        harness.clock.advance(to: 101.25)
        await harness.play(item: 0)
        let stages = harness.startupStages.filter { $0.trace == trace.id }
        #expect(stages.map(\.stage) == [.commandReceived, .chapterReady, .itemQueued, .demandSent, .audioStarted])
        #expect(stages.allSatisfy { $0.kind == .start })
        #expect(stages.last?.milliseconds == 250)
        // Closed: the next demand carries no trace.
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.trace == nil)
    }

    @Test func aTraceThatNeverReachesAudioGivesUpAfter30Seconds() async throws {
        let harness = Harness()
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.advance(to: 129)
        #expect(!harness.startupStages.contains { $0.stage == .gaveUp })
        await harness.advance(to: 130)
        let gaveUp = try #require(harness.startupStages.first { $0.stage == .gaveUp })
        #expect(gaveUp.milliseconds == 30_000)
        #expect(harness.coordinator.trace == nil)
    }

    @Test func aSeekWhileListeningIsTracedAndOneWhilePausedIsNot() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.trace.map { _ in true } == true)
        #expect(harness.startupStages.last { $0.stage == .commandReceived }?.kind == .seek)
        #expect(harness.scheduler.lastDemand?.ramp?.kind == .seek)

        await harness.coordinator.pause()
        await harness.settle()
        let opened = harness.startupStages.filter { $0.stage == .commandReceived }.count
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.startupStages.filter { $0.stage == .commandReceived }.count == opened)
    }

    /// F3: with nothing stored at the playhead, the scheduler hears of the play before the
    /// session is activated and the renderer started, so the request goes out meanwhile.
    @Test func aPlayIntoTextWithNoAudioAsksTheSchedulerBeforeTheSessionStarts() async throws {
        let harness = Harness()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        harness.scheduler.clear()
        harness.session.hold()
        let playing = Task { try await harness.coordinator.play() }
        await harness.waitUntil { harness.session.heldCount == 1 }
        #expect(harness.session.heldCount == 1)
        #expect(harness.scheduler.triggers == [.playbackCommand(startsPlayback: true)])
        #expect(harness.scheduler.lastDemand?.activity.wantsAudio == true)
        #expect(harness.scheduler.lastDemand?.ramp == .start(anchor: harness.sentence(0, 0)))
        harness.session.release()
        #expect(try await playing.value == .waitingForCloud)
        await harness.settle()
        #expect(harness.scheduler.triggers == [.playbackCommand(startsPlayback: true)])
        #expect(harness.scheduler.lastDemand?.activity == .waitingForNetwork(since: 100))
    }

    @Test func aPlayWithAudioStoredAsksAfterTheRendererRuns() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        harness.scheduler.clear()
        harness.log.clear()
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.scheduler.triggers == [.playbackCommand(startsPlayback: true)])
        #expect(harness.scheduler.demands.allSatisfy { $0.activity != .paused })
    }
}

/// Decision 85: the demand is sent again as the time stayed passes 3 s, where the ramp's
/// second piece and a retune's First Request become due, not up to a second later.
@MainActor @Suite struct StayRefreshTimingTests {
    @Test func theRefreshMeetsTheThreeSecondMark() {
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 0) == 1)
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 2.5) == 0.5)
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 2.999) == 3 - 2.999)
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 3) == 1)
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 3.001) == 1)
        #expect(PlaybackCoordinator.stayRefreshDelay(stayed: 40) == 1)
    }

    /// The refresh timed for the mark reads the mark itself, not a hair under it (audible
    /// since 7.7 s, 2.6 s stayed: plain arithmetic gives 2.999999999999999 at the deadline,
    /// which waits for the next refresh) and not over it.
    @Test func theTimeStayedAtTheRefreshIsTheMark() {
        var stayed = StayedTime()
        stayed.setAudible(true, now: 7.7)
        let now = 7.7 + 2.6
        let deadline = now + PlaybackCoordinator.stayRefreshDelay(stayed: stayed.seconds(now: now))
        #expect(stayed.seconds(now: deadline) == SeekBuyingDefaults.secondPieceAfterSeconds)
    }
}
