import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// PLAN 7's lifecycle table row by row, through the coordinator and its adapters.
@MainActor @Suite struct CoordinatorLifecycleTests {
    /// Playing the first of two stored pieces.
    static func playing(preferences: ListeningPreferences = ListeningPreferences()) async throws -> Harness {
        let harness = Harness(preferences: preferences)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        return harness
    }

    @Test func pauseKeepsTheSessionNowPlayingAndTheQueueAndBeginsOneTask() async throws {
        let harness = try await Self.playing()
        let queued = harness.queue.map(\.id)
        harness.log.clear()
        await harness.coordinator.pause()

        #expect(harness.renderer.calls.last == .pause)
        #expect(!harness.log.all.contains("renderer.stop"))
        #expect(!harness.log.all.contains("session.deactivate"))
        #expect(!harness.log.all.contains("nowPlaying.clear"))
        #expect(harness.log.all.filter { $0 == "task.begin" }.count == 1)
        #expect(harness.nowPlaying.infos.last?.state == .paused)
        #expect(harness.nowPlaying.infos.last?.rate == 0)
        #expect(harness.queue.map(\.id) == queued)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.scheduler.lastDemand?.activity == .paused)
        #expect(harness.coordinator.keepReadyDeadline == 120)
        #expect(harness.lifecycleEvents.contains(.pauseRequested))
        // The command handlers stay as they were configured at launch.
        #expect(harness.remote.all.count == 1)
    }

    @Test func aResumeWithinTheWindowPlaysOnWhatWasQueued() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.pause()
        await harness.advance(to: 110)
        harness.renderer.clearCalls()
        #expect(try await harness.coordinator.play() == .cloudAudio)
        await harness.settle()
        #expect(harness.renderer.calls.contains(.play))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(!harness.renderer.calls.contains { if case .enqueue = $0 { true } else { false } })
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.keepReadyDeadline == nil)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func afterTheWindowDecodedAudioIsReleasedAndTheTaskEnded() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.pause()
        await harness.advance(to: 119.9)
        #expect(harness.tasks.held.count == 1)
        #expect(!harness.renderer.calls.contains(.stop))
        await harness.advance(to: 120)
        #expect(harness.renderer.calls.last == .stop)
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.queue.isEmpty)
        #expect(harness.session.deactivations == 0)
        #expect(harness.nowPlaying.clearCount == 0)
        #expect(harness.lifecycleEvents.contains(.graceWindowEnded))

        // A resume from cold queues again from the playhead.
        harness.renderer.clearCalls()
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.session.activations == 2)
        #expect(harness.renderer.calls.contains { if case .enqueue = $0 { true } else { false } })
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 0)
    }

    @Test func anExpiringTaskIsEndedAtOnce() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.pause()
        #expect(harness.tasks.held.count == 1)
        harness.tasks.expireLast()
        await harness.waitUntil { harness.tasks.held.isEmpty && harness.coordinator.keepReadyDeadline == nil }
        await harness.settle()
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.renderer.calls.last == .stop)
        #expect(harness.coordinator.keepReadyDeadline == nil)
        #expect(harness.lifecycleEvents.contains(.backgroundTaskExpired))
    }

    @Test func anExpiringTaskIsEndedWhileACommandIsStillRunning() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.pause()
        harness.session.hold()
        let play = Task { @MainActor in try await harness.coordinator.play() }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.tasks.expireLast()
        await harness.waitUntil { harness.tasks.held.isEmpty }
        // Ended although the play command still has the coordinator.
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.session.heldCount == 1)
        harness.session.release()
        _ = try await play.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func anInterruptionWithShouldResumeResumes() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.renderer.calls.last == .pause)
        #expect(harness.coordinator.snapshot.state == .paused)
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.session.activations == 2)
        #expect(harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func anInterruptionWithoutShouldResumeStaysPaused() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.interruptionBegan())
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.tasks.held.count == 1)
    }

    @Test func aPauseDuringAnInterruptionIsKept() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.interruptionBegan())
        await harness.coordinator.handle(.remoteCommand(.pause))
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.session.activations == 1)
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func anEngineResetWhilePausedDoesNotPlay() async throws {
        let harness = try await Self.playing()
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.5)))
        await harness.coordinator.pause()
        harness.renderer.clearCalls()
        await harness.deliver(.engineReset(lastPosition: RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.5))))
        #expect(harness.renderer.calls.first == .stop)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        // Queued again from the sentence that was playing, for the resume.
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 1)
    }

    /// Nothing playing (the last item played to its end, playback waits for audio): the
    /// reset says nothing again; the next audio starts after the sentence heard whole.
    @Test func anEngineResetDuringAWaitDoesNotRepeatTheSentenceHeard() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.isEmpty)
        await harness.deliver(.engineReset(lastPosition: nil))
        await harness.store(chapter: 0, [0..<3, 3..<6], publish: true)
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 3)
    }

    /// A download's audio of a chapter playback is not in is not kept; the chapter's audio
    /// is read when playback gets there.
    @Test func audioOfAChapterNotInUseIsNotKept() async throws {
        let harness = Harness(chapters: (0..<4).map { Fixture.chapter($0, paragraphs: [3]) })
        await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.store(chapter: 3, [0..<3], publish: true)
        #expect(harness.coordinator.book?.audio[3] == nil)
        #expect(harness.coordinator.book?.audio[0] != nil)
    }

    @Test func anEngineResetWhilePlayingQueuesAgainAndPlays() async throws {
        let harness = try await Self.playing()
        let old = harness.queue.map(\.id)
        let last = RenderPosition(item: old[0], sample: CanonicalAudio.sampleCount(forSeconds: 4.5))
        harness.renderer.clearCalls()
        await harness.deliver(.engineReset(lastPosition: last))
        let calls = harness.renderer.calls
        let stop = try #require(calls.firstIndex(of: .stop))
        let play = try #require(calls.firstIndex(of: .play))
        #expect(stop < play)
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 2)
        #expect(!harness.queue.contains { old.contains($0.id) })
        // The old items' late events do not play anything twice.
        await harness.deliver(.started(old[1]))
        #expect(harness.queue.allSatisfy { !old.contains($0.id) })
        #expect(harness.pieces.played.count == 1)
    }

    /// A lost output (the renderer's output watch) is recorded with its count, so a device's
    /// diagnostics tell it from a configuration change; the reset that follows is the answer,
    /// as for any other.
    @Test func aLostOutputIsRecordedAndItsResetAnswered() async throws {
        let harness = try await Self.playing()
        let old = harness.queue.map(\.id)
        let last = RenderPosition(item: old[0], sample: CanonicalAudio.sampleCount(forSeconds: 4.5))
        harness.renderer.clearCalls()
        await harness.deliver(.outputLost(inARow: 2))
        #expect(harness.renderer.calls.isEmpty)
        #expect(harness.coordinator.snapshot.state == .playing)
        let lost = harness.diagnostics.events.compactMap { event -> PlaybackDiagnostic? in
            if case .playback(let playback) = event, playback.event == .outputLost { playback } else { nil }
        }
        #expect(lost == [PlaybackDiagnostic(.outputLost, value: 2)])

        await harness.deliver(.engineReset(lastPosition: last))
        let calls = harness.renderer.calls
        let stop = try #require(calls.firstIndex(of: .stop))
        let play = try #require(calls.firstIndex(of: .play))
        #expect(stop < play)
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 2)
        #expect(Array(harness.playbackEvents.suffix(2)) == [.outputLost, .engineReset])
    }

    @Test func aMediaServicesResetRebuildsTheGraph() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.mediaServicesReset)
        #expect(harness.renderer.calls.contains(.rebuild))
        #expect(harness.session.activations == 2)
        #expect(harness.lifecycleEvents.contains(.mediaServicesReset))

        await harness.coordinator.pause()
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.mediaServicesReset)
        #expect(harness.renderer.calls == [.rebuild])
        #expect(harness.session.activations == 2)
    }

    @Test func losingTheOutputPauses() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.routeChanged(.other))
        #expect(harness.coordinator.snapshot.state == .playing)
        await harness.coordinator.handle(.routeChanged(.oldDeviceUnavailable))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.renderer.calls.last == .pause)
        #expect(harness.session.deactivations == 0)
    }

    @Test func stopAndCloseAloneDeactivateTheSessionAndClearNowPlaying() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.pause()
        try await harness.coordinator.togglePlayPause()
        #expect(harness.session.deactivations == 0)
        #expect(harness.nowPlaying.clearCount == 0)

        await harness.coordinator.stop()
        #expect(harness.session.deactivations == 1)
        #expect(harness.nowPlaying.clearCount == 1)
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.book != nil)
        #expect(harness.scheduler.lastDemand?.activity == .idle)
        let published = harness.nowPlaying.infos.count
        // Nothing reappears on the lock screen until the next play.
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        #expect(harness.nowPlaying.infos.count == published)

        _ = try await harness.coordinator.play()
        #expect(harness.nowPlaying.infos.count > published)
        await harness.coordinator.closeBook()
        #expect(harness.session.deactivations == 2)
        #expect(harness.nowPlaying.clearCount == 2)
        #expect(harness.coordinator.snapshot.state == .idle)
        #expect(harness.coordinator.snapshot.book == nil)
        #expect(harness.scheduler.lastDemand?.bookID == nil)
    }

    @Test func theFirstEventAfterAQuietBackgroundIsAResumeFromSuspension() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.pause()
        await harness.advance(to: 120)
        harness.scheduler.clear()
        // Hours later, the lock screen's play.
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.scheduler.triggers.first == .resumedFromSuspension)
        #expect(harness.scheduler.triggers.contains(.playbackCommand(startsPlayback: true)))
        // Queued again from the disk, waiting for its first sample.
        #expect(harness.coordinator.snapshot.state == .loading)
        #expect(harness.lifecycleEvents.contains(.resumedFromSuspension))
        // Only the first.
        harness.scheduler.clear()
        await harness.coordinator.pause()
        #expect(!harness.scheduler.triggers.contains(.resumedFromSuspension))
    }

    /// A call in the background begins no background task: the app may be suspended for
    /// its length, so its end is a resume from suspension too (PLAN 6.7 rule 1).
    @Test func anInterruptionInTheBackgroundEndsAsAResumeFromSuspension() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.handle(.interruptionBegan())
        harness.scheduler.clear()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.scheduler.triggers.first == .resumedFromSuspension)
    }

    @Test func foregroundAndProtectedDataAreTriggers() async throws {
        let harness = Harness()
        await harness.start()
        await harness.coordinator.handle(.enteredForeground)
        await harness.coordinator.handle(.protectedDataAvailable)
        #expect(harness.scheduler.triggers == [.enteredForeground, .protectedDataAvailable])
        // Quiet in the background, then back: the app may have been suspended in between.
        await harness.coordinator.handle(.enteredBackground)
        harness.scheduler.clear()
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.scheduler.triggers == [.resumedFromSuspension, .enteredForeground])
    }

    @Test func remotePlayPauseAndToggleCallTheCommands() async throws {
        let harness = try await Self.playing()
        await harness.coordinator.handle(.remoteCommand(.togglePlayPause))
        #expect(harness.coordinator.snapshot.state == .paused)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .playing)
        await harness.coordinator.handle(.remoteCommand(.pause))
        #expect(harness.coordinator.snapshot.state == .paused)
        await harness.coordinator.handle(.remoteCommand(.stop))
        #expect(harness.session.deactivations == 1)
    }
}
