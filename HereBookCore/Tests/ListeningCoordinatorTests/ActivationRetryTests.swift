import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// A resume or a play the system refuses with `'!pla'` (test build 9, in the car: the
/// activation 0.2 s after an interruption's end failed while CarPlay moved the output) is
/// tried again on the coordinator's clock (`ActivationRetry`): paused and ready meanwhile,
/// ended by any command, a new interruption or the output going away.
@MainActor @Suite struct ActivationRetryTests {
    /// `AVAudioSessionErrorCodeCannotStartPlaying`.
    private static let refused = AudioSessionError.activationFailed(code: 561_015_905)
    private static let refusedError = PlaybackError.sessionActivationFailed(code: 561_015_905)
    private static let headphones = AudioRoute(ports: [.bluetoothA2DP])

    /// Playing at 100 s on the listening clock, then interrupted; the interruption ends at
    /// 100 s with the recommendation to resume, and the system refuses the activation.
    private func refusedResume() async throws -> Harness {
        let harness = try await CoordinatorLifecycleTests.playing()
        harness.session.setRoute(Self.headphones)
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.fail(with: Self.refused)
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        return harness
    }

    private func entries(_ harness: Harness, _ event: LifecycleDiagnostic.Event) -> [LifecycleDiagnostic] {
        harness.diagnostics.events.compactMap { logged -> LifecycleDiagnostic? in
            if case .lifecycle(let entry) = logged { entry } else { nil }
        }.filter { $0.event == event }
    }

    // MARK: - Resume

    @Test func aRefusedResumeStaysReadyAndIsTriedAgain() async throws {
        let harness = try await refusedResume()
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.state == .paused)
        // Not reported while it is tried again.
        #expect(harness.coordinator.snapshot.lastError == nil)
        // Ready, as after a pause: the background task and the window, not the cold pause.
        #expect(harness.coordinator.lifecycle.phase == .pausedReady(since: 100))
        #expect(harness.tasks.held.count == 1)
        #expect(harness.coordinator.keepReadyDeadline == 120)
        #expect(harness.coordinator.activationRetry?.deadline == 100.5)
        #expect(entries(harness, .sessionActivationFailed).last?.attempt == 0)
        #expect(entries(harness, .activationRetryScheduled).map(\.code) == [1])
        #expect(entries(harness, .activationRetryScheduled).map(\.seconds) == [0.5])
    }

    @Test func aRetrySucceedsAtTheSecondAttempt() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.5)
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.activationRetry?.deadline == 101)

        harness.session.fail(with: nil)
        await harness.advance(to: 101)
        #expect(harness.session.activations == 4)
        #expect(harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.activationRetry == nil)
        // Playing again lets the window and the task go.
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.keepReadyDeadline == nil)

        #expect(entries(harness, .sessionActivationFailed).map(\.attempt) == [0, 1])
        #expect(entries(harness, .sessionActivated).last?.attempt == 2)
        #expect(entries(harness, .activationRetryScheduled).map(\.code) == [1, 2])
        #expect(entries(harness, .activationRetryScheduled).map(\.seconds) == [0.5, 1])
        let succeeded = try #require(entries(harness, .activationRetrySucceeded).first)
        #expect(succeeded.code == 2)
        #expect(succeeded.seconds == 1)
    }

    @Test func theRetriesGiveUpAfterFifteenSecondsAndStayReady() async throws {
        let harness = try await refusedResume()
        for time in [100.5, 101, 102, 104, 108] { await harness.advance(to: time) }
        #expect(harness.session.activations == 7)
        #expect(entries(harness, .sessionActivationFailed).map(\.attempt) == [0, 1, 2, 3, 4, 5])
        // After the last scheduled retry, only the give-up is due.
        #expect(harness.coordinator.activationRetry?.deadline == 115)
        await harness.advance(to: 114.9)
        #expect(harness.session.activations == 7)
        #expect(harness.coordinator.snapshot.lastError == nil)

        await harness.advance(to: 115)
        #expect(harness.session.activations == 7)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.lifecycle.phase == .pausedReady(since: 100))
        #expect(harness.tasks.held.count == 1)
        let gaveUp = try #require(entries(harness, .activationRetryGaveUp).first)
        #expect(gaveUp.code == 5)
        #expect(gaveUp.seconds == 15)

        // The window ends as after a pause.
        await harness.advance(to: 120)
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
    }

    @Test func aPauseDuringTheRetriesEndsThem() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.5)
        await harness.coordinator.pause()
        #expect(harness.coordinator.activationRetry == nil)
        for time in [101.0, 102, 104, 108, 115] { await harness.advance(to: time) }
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.state == .paused)
        let canceled = try #require(entries(harness, .activationRetryCanceled).first)
        #expect(canceled.code == 1)
        #expect(entries(harness, .activationRetryGaveUp).isEmpty)
    }

    @Test func aRemoteCommandDuringTheRetriesEndsThem() async throws {
        let harness = try await refusedResume()
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        #expect(harness.coordinator.activationRetry == nil)
        for time in [100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
        #expect(harness.lifecycleEvents.contains(.activationRetryCanceled))
    }

    /// A new interruption ends the retries; it interrupts playback (the listener meant to
    /// listen), so its own end resumes by the usual rules.
    @Test func aNewInterruptionEndsThemAndItsEndResumes() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.2)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.keepReadyDeadline == nil)
        for time in [100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)

        harness.session.fail(with: nil)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func aRouteChangeBringsTheNextRetryToSoonAfterIt() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.1)
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 1, previousRoute: AudioRoute(ports: [.carAudio]))))
        let due = try #require(harness.coordinator.activationRetry?.deadline)
        #expect(abs(due - 100.4) < 1e-9)
        #expect(harness.session.activations == 2)
        let scheduled = try #require(entries(harness, .activationRetryScheduled).last)
        #expect(scheduled.code == 1)
        #expect(abs((scheduled.seconds ?? 0) - 0.4) < 1e-9)

        harness.session.fail(with: nil)
        await harness.advance(by: 0.3)
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(entries(harness, .activationRetrySucceeded).first?.code == 1)
    }

    /// A change soon after a retry that is due sooner anyway changes nothing.
    @Test func aRouteChangeNeverDelaysARetry() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.4)
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 8)))
        #expect(harness.coordinator.activationRetry?.deadline == 100.5)
    }

    /// The output going away still pauses, and lets the retries go.
    @Test func losingTheOutputEndsThemAndStaysPaused() async throws {
        let harness = try await refusedResume()
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 2, previousRoute: Self.headphones)))
        #expect(harness.coordinator.activationRetry == nil)
        harness.session.fail(with: nil)
        for time in [100.3, 100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.lifecycleEvents.contains(.activationRetryCanceled))
    }

    @Test func losingTheOutputWhilePlayingStillPauses() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 1, previousRoute: Self.headphones)))
        #expect(harness.coordinator.snapshot.state == .playing)
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 2, previousRoute: Self.headphones)))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.renderer.calls.last == .pause)
        // The log keeps the system's raw reason and the outputs before the change.
        let changes = entries(harness, .routeChanged)
        #expect(changes.map(\.code) == [1, 2])
        #expect(changes.map(\.previousRoute) == [[.bluetoothA2DP], [.bluetoothA2DP]])
    }

    /// Only `'!pla'` is tried again: another refusal pauses (ready) and is reported at once.
    @Test func anotherFailureIsNotTriedAgain() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == .sessionActivationFailed(code: 561_017_449))
        #expect(harness.coordinator.lifecycle.phase == .pausedReady(since: 100))
        #expect(harness.tasks.held.count == 1)
        for time in [100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
    }

    /// A retry that fails otherwise gives up at once.
    @Test func aRetryThatFailsOtherwiseGivesUp() async throws {
        let harness = try await refusedResume()
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        await harness.advance(by: 0.5)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == .sessionActivationFailed(code: 561_017_449))
        #expect(entries(harness, .activationRetryGaveUp).first?.code == 1)
    }

    /// Resume After Short Interruptions resumes through the same path, and is retried too.
    @Test func aBriefInterruptionsResumeIsTriedAgain() async throws {
        let harness = try await CoordinatorLifecycleTests.playing(
            preferences: ListeningPreferences(resumesAfterBriefInterruptions: true))
        harness.session.setRoute(Self.headphones)
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.fail(with: Self.refused)
        await harness.advance(by: 0.3)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
        #expect(harness.coordinator.activationRetry != nil)
        harness.session.fail(with: nil)
        await harness.advance(by: 0.5)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func theInterruptionsContextIsLogged() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.handle(.interruptionBegan(SessionDeactivation(source: 2, reason: 0)))
        let entry = try #require(entries(harness, .sessionInterrupted).last)
        #expect(entry.source == 2)
        #expect(entry.code == 0)
    }

    // MARK: - Play

    /// Paused at 100 s, then a play the system refuses; the command waits for its retries.
    private func refusedPlay(_ harness: Harness) async -> Task<PlayStart, any Error> {
        harness.session.fail(with: Self.refused)
        let play = Task { @MainActor in try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.activationRetry != nil }
        await harness.settle()
        return play
    }

    @Test func aRefusedPlayIsTriedTwiceThenReported() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.lastError == nil)
        await harness.advance(to: 100.5)
        #expect(harness.session.activations == 3)
        await harness.advance(to: 101.5)
        #expect(harness.session.activations == 4)
        await #expect(throws: Self.refusedError) { try await play.value }
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .activationRetryGaveUp).first?.code == 2)
        await harness.advance(to: 104)
        #expect(harness.session.activations == 4)
    }

    @Test func aRefusedPlayThatThenActivatesPlays() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        harness.session.fail(with: nil)
        await harness.advance(to: 100.5)
        #expect(try await play.value == .cloudAudio)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.tasks.held.isEmpty)
    }

    /// A pause in between ends the retries; the play returns as committed (the pause is
    /// what counts) and reports nothing.
    @Test func aPauseDuringAPlaysRetriesEndsThem() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        await harness.coordinator.pause()
        _ = try await play.value
        for time in [100.5, 101.5, 103] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// A remote play is reported as failed only once its retries give up.
    @Test func aRefusedRemotePlayIsReportedWhenTheRetriesGiveUp() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(!harness.lifecycleEvents.contains(.remoteCommandFailed))
        await harness.advance(to: 100.5)
        await harness.advance(to: 101.5)
        #expect(harness.session.activations == 4)
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
    }

    /// Any other refusal of a play is reported at once, as before.
    @Test func anotherRefusalOfAPlayIsReportedAtOnce() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        await #expect(throws: PlaybackError.sessionActivationFailed(code: 561_017_449)) {
            try await harness.coordinator.play()
        }
        #expect(harness.coordinator.activationRetry == nil)
    }
}
