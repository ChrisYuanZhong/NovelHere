import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// A resume or a play the system refuses with `'!pla'` (test build 9, in the car: the
/// activation 0.2 s after an interruption's end failed while CarPlay moved the output) is
/// tried again on the coordinator's clock (`ActivationRetry`): paused and ready meanwhile,
/// ended by any command, a new interruption or the output going away.
///
/// A command that waits for retries runs in a `CommandTask`, whose result is read without
/// hanging when nothing finishes it; the time limit catches any other wait.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ActivationRetryTests {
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
        // Ready, as after a pause: the background task and the window, not the cold pause;
        // and the retries' own task.
        #expect(harness.coordinator.lifecycle.phase == .pausedReady(since: 100))
        #expect(harness.tasks.held.count == 2)
        #expect(harness.coordinator.activationRetryTask != nil)
        #expect(harness.coordinator.keepReadyDeadline == 120)
        #expect(harness.coordinator.activationRetry?.deadline == 100.5)
        #expect(entries(harness, .sessionActivationFailed).last?.attempt == 0)
        // Decision 61: the route goes with every session event, the refusal included.
        #expect(entries(harness, .sessionActivationFailed).last?.route == [.bluetoothA2DP])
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
    private func refusedPlay(_ harness: Harness) async -> CommandTask<PlayStart> {
        harness.session.fail(with: Self.refused)
        let play = CommandTask { try await harness.coordinator.play() }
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
        await #expect(throws: Self.refusedError) { try await play.value(harness) }
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .activationRetryGaveUp).first?.code == 2)
        await harness.advance(to: 104)
        #expect(harness.session.activations == 4)
    }

    /// A play that starts at a retry is carried out as a play: the scheduler hears the
    /// play command once the renderer runs (`carryOutRefusedPlay`).
    @Test func aRefusedPlayThatThenActivatesPlays() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        harness.scheduler.clear()
        harness.session.fail(with: nil)
        await harness.advance(to: 100.5)
        #expect(try await play.value(harness) == .cloudAudio)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.scheduler.triggers.contains(.playbackCommand(startsPlayback: true)))
    }

    /// A pause in between ends the retries; the play returns as committed (the pause is
    /// what counts) and reports nothing.
    @Test func aPauseDuringAPlaysRetriesEndsThem() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        await harness.coordinator.pause()
        _ = try await play.value(harness)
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

    /// After the app's Stop the book has no listening position (decision 68): a play of it
    /// that the system refuses shows nothing on the lock screen or CarPlay, whose Play would
    /// be ignored there (`RemoteGate`): not while it is retried, not when the retries give
    /// up, nor after a refusal reported at once. Now Playing comes back once audio starts.
    @Test func aRefusedPlayAfterStopShowsNoNowPlayingUntilAudioStarts() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .fullPlayer)
        await harness.settle()
        let published = harness.nowPlaying.infos.count
        let play = await refusedPlay(harness)
        #expect(harness.nowPlaying.infos.count == published)
        await harness.advance(by: 0.5)
        await harness.advance(by: 1)
        await #expect(throws: Self.refusedError) { try await play.value(harness) }
        #expect(entries(harness, .activationRetryGaveUp).count == 1)
        #expect(harness.nowPlaying.infos.count == published)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        await #expect(throws: PlaybackError.sessionActivationFailed(code: 561_017_449)) {
            try await harness.coordinator.play()
        }
        #expect(harness.nowPlaying.infos.count == published)
        harness.session.fail(with: nil)
        try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.nowPlaying.infos.count > published)
        #expect(harness.nowPlaying.infos.last?.bookID == Fixture.bookID)
    }

    // MARK: - A play during a resume's retries

    /// A play while a refused resume is retried, refused too (build 9: a play 4.5 s after
    /// the resume's refusal): the resume's retries go on for it, keeping their schedule,
    /// give-up time and route-change retries, with the play's own two added; the play waits
    /// for them.
    @Test func aPlayDuringAResumesRetriesTakesThemOver() async throws {
        let harness = try await refusedResume()
        for time in [100.5, 101, 102, 104, 104.5] { await harness.advance(to: time) }
        #expect(harness.session.activations == 6)
        let play = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.pendingPlayOutcome != nil }
        await harness.settle()
        #expect(harness.session.activations == 7)
        let retry = try #require(harness.coordinator.activationRetry)
        #expect(retry.purpose == .resume)
        #expect(retry.since == 100)
        #expect(retry.givesUpAt == 115)
        #expect(retry.deadline == 105)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.lifecycle.phase == .pausedReady(since: 100))

        // The play's own retries, then the resume's next one.
        await harness.advance(to: 105)
        await harness.advance(to: 106)
        #expect(harness.session.activations == 9)
        #expect(harness.coordinator.activationRetry?.deadline == 108)
        // A route change still brings one sooner.
        await harness.advance(to: 107)
        await harness.coordinator.handle(.routeChanged(RouteChange(code: 1)))
        let due = try #require(harness.coordinator.activationRetry?.deadline)
        #expect(abs(due - 107.3) < 1e-9)

        harness.scheduler.clear()
        harness.session.fail(with: nil)
        await harness.advance(to: 107.3)
        #expect(try await play.value(harness) == .cloudAudio)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.tasks.held.isEmpty)
        // Carried out as the play it is for.
        #expect(harness.scheduler.triggers.contains(.playbackCommand(startsPlayback: true)))
        #expect(entries(harness, .activationRetryGaveUp).isEmpty)
        #expect(entries(harness, .activationRetryCanceled).isEmpty)
    }

    /// A second play refused during a resume's retries takes them over from the first: the
    /// first returns as committed then (superseded, not left waiting), the second when the
    /// retry starts playback, and every task is ended once.
    @Test func aSecondPlayDuringAResumesRetriesSupersedesTheFirst() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.2)
        let first = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.pendingPlayOutcome != nil }
        await harness.settle()
        #expect(harness.session.activations == 3)
        let firstOutcome = try #require(harness.coordinator.pendingPlayOutcome)
        #expect(!first.hasReturned)

        await harness.advance(by: 0.1)
        let second = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.pendingPlayOutcome !== firstOutcome }
        await harness.settle()
        #expect(harness.session.activations == 4)
        _ = try await first.value(harness)
        #expect(!second.hasReturned)
        let retry = try #require(harness.coordinator.activationRetry)
        #expect(retry.purpose == .resume)
        #expect(retry.deadline == 100.5)
        #expect(harness.coordinator.snapshot.lastError == nil)

        harness.session.fail(with: nil)
        await harness.advance(to: 100.5)
        #expect(try await second.value(harness) == .cloudAudio)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(entries(harness, .activationRetrySucceeded).count == 1)
        #expect(everyTaskEndedOnce(harness))
    }

    /// A remote play refused during a resume's retries is reported failed only when they
    /// give up, at the resume's give-up time, not the play's.
    @Test func aRemotePlayDuringAResumesRetriesIsReportedOnlyWhenTheyGiveUp() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.3)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.session.activations == 3)
        let retry = try #require(harness.coordinator.activationRetry)
        #expect(retry.purpose == .resume)
        #expect(retry.givesUpAt == 115)
        // The resume's retries and the play's (100.8 and 101.8).
        for time in [100.5, 100.8, 101, 101.8, 102, 104, 108] { await harness.advance(to: time) }
        #expect(harness.session.activations == 10)
        await harness.advance(to: 114.9)
        #expect(entries(harness, .remoteCommandFailed).isEmpty)
        #expect(harness.coordinator.snapshot.lastError == nil)

        await harness.advance(to: 115)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(entries(harness, .activationRetryGaveUp).count == 1)
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    // MARK: - An interruption during a play's retries

    /// The listener asked to listen: a new interruption during a play's retries interrupts
    /// playback, the play returns as committed, and the interruption's end resumes.
    @Test func anInterruptionDuringAPlaysRetriesIsAnInterruptionOfPlayback() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        await harness.advance(by: 0.2)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(try await play.value(harness) == .cloudAudio)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.tasks.held.isEmpty)
        for time in [100.5, 101.5, 103] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)

        harness.scheduler.clear()
        harness.session.fail(with: nil)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(!harness.lifecycleEvents.contains(.remoteCommandFailed))
        // The resume carries out the play the listener asked for.
        #expect(harness.scheduler.triggers.contains(.playbackCommand(startsPlayback: true)))
    }

    /// The play is reported failed when the interruption's end does not resume.
    @Test func aPlayInterruptedDuringItsRetriesIsReportedIfItDoesNotStart() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        await harness.advance(by: 0.2)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(entries(harness, .remoteCommandFailed).isEmpty)
        #expect(harness.coordinator.snapshot.lastError == nil)

        await harness.advance(by: 10)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.session.activations == 2)
    }

    /// Resume After Short Interruptions (decision 60) counts it as an interruption of
    /// playback too.
    @Test func aBriefInterruptionDuringAPlaysRetriesResumesAfterIt() async throws {
        let harness = try await CoordinatorLifecycleTests.playing(
            preferences: ListeningPreferences(resumesAfterBriefInterruptions: true))
        harness.session.setRoute(Self.headphones)
        await harness.coordinator.pause()
        let play = await refusedPlay(harness)
        await harness.advance(by: 0.2)
        await harness.coordinator.handle(.interruptionBegan())
        _ = try await play.value(harness)
        harness.session.fail(with: nil)
        await harness.advance(by: 0.3)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
        #expect(entries(harness, .sessionInterruptionEnded).last?.code == 2)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    /// A resume at the interruption's end refused again is retried for the play: a remote
    /// play is reported failed when those retries give up.
    @Test func aRemotePlayInterruptedAndRefusedAgainIsReportedWhenTheResumeGivesUp() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        await harness.advance(by: 0.2)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.advance(to: 101)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.activationRetry?.purpose == .resume)
        #expect(harness.coordinator.snapshot.lastError == nil)
        for time in [101.5, 102, 103, 105, 109, 115.9] { await harness.advance(to: time) }
        #expect(entries(harness, .remoteCommandFailed).isEmpty)

        await harness.advance(to: 116)
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
    }

    // MARK: - The retries' background task

    /// A cold pause in the background (a car's play long after a pause), refused: no pause
    /// task is held, so the retries hold one of their own until they give up.
    private func refusedColdRemotePlay() async throws -> Harness {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.pause()
        await harness.advance(to: 121)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
        #expect(harness.tasks.held.isEmpty)
        harness.session.fail(with: Self.refused)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.coordinator.activationRetry != nil)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
        return harness
    }

    /// Every task begun was ended, once.
    private func everyTaskEndedOnce(_ harness: Harness) -> Bool {
        harness.tasks.held.isEmpty && harness.tasks.ended.count == Set(harness.tasks.ended).count
    }

    @Test func aPlayRefusedFromAColdPauseHoldsATaskUntilItsRetriesGiveUp() async throws {
        let harness = try await refusedColdRemotePlay()
        #expect(harness.tasks.held.count == 1)
        await harness.advance(to: 121.5)
        #expect(harness.tasks.held.count == 1)
        await harness.advance(to: 122.5)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(everyTaskEndedOnce(harness))
    }

    @Test func aPlayRefusedFromAStopHoldsATaskUntilItPlays() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.stop()
        #expect(harness.tasks.held.isEmpty)
        let play = await refusedPlay(harness)
        #expect(harness.coordinator.lifecycle.phase == .stopped)
        #expect(harness.tasks.held.count == 1)
        harness.session.fail(with: nil)
        await harness.advance(by: 0.5)
        _ = try await play.value(harness)
        // Started again from the stop: the renderer runs, the first item is on its way.
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(everyTaskEndedOnce(harness))
    }

    @Test func aCommandDuringTheRetriesEndsTheirTask() async throws {
        let harness = try await refusedColdRemotePlay()
        await harness.coordinator.handle(.remoteCommand(.pause))
        #expect(harness.coordinator.activationRetry == nil)
        #expect(everyTaskEndedOnce(harness))
    }

    /// The system expires the retries' task: it is ended, and the retries give up and
    /// report at once (a suspended process makes none).
    @Test func whenTheRetriesTaskExpiresTheyGiveUp() async throws {
        let harness = try await refusedColdRemotePlay()
        harness.tasks.expireLast()
        await harness.waitUntil { harness.coordinator.activationRetry == nil }
        await harness.settle()
        #expect(harness.coordinator.activationRetry == nil)
        #expect(everyTaskEndedOnce(harness))
        #expect(harness.lifecycleEvents.contains(.backgroundTaskExpired))
        #expect(entries(harness, .remoteCommandFailed).map(\.code) == [1])
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        await harness.advance(to: 125)
        #expect(harness.session.activations == 2)
    }

    /// A play refused near the end of the pause's window: the window ends (and the pause's
    /// task with it) while the retries go on, still holding theirs.
    @Test func theRetriesTaskOutlastsTheGraceWindow() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        await harness.advance(to: 119.2)
        let play = await refusedPlay(harness)
        #expect(harness.tasks.held.count == 2)
        await harness.advance(to: 120)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
        #expect(harness.coordinator.activationRetry?.deadline == 120.7)
        #expect(harness.tasks.held.count == 1)
        harness.session.fail(with: nil)
        await harness.advance(to: 120.7)
        _ = try await play.value(harness)
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(everyTaskEndedOnce(harness))
    }

    // MARK: - An App Intent's play

    /// An intent that can come to the foreground has its play's refusal at once
    /// (`retryingRefusal` false): its foreground fallback runs within the deadline.
    @Test func anIntentsPlayIsNotRetried() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        let play = CommandTask { try await harness.coordinator.play(retryingRefusal: false) }
        await harness.waitUntil { harness.session.activations == 2 }
        await harness.settle()
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
        // (Not stuck if it were retried after all.)
        for time in [100.5, 101.5, 104] { await harness.advance(to: time) }
        await #expect(throws: Self.refusedError) { try await play.value(harness) }
        #expect(harness.session.activations == 2)
        #expect(harness.tasks.held.count == 1)
    }

    @Test func anIntentsToggleIsNotRetried() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        let toggle = CommandTask { try await harness.coordinator.togglePlayPause(retryingRefusal: false) }
        await harness.waitUntil { harness.session.activations == 2 }
        await harness.settle()
        #expect(harness.coordinator.activationRetry == nil)
        for time in [100.5, 101.5, 104] { await harness.advance(to: time) }
        await #expect(throws: Self.refusedError) { try await toggle.value(harness) }
        #expect(harness.session.activations == 2)
    }

    /// The intent's refusal comes back at once; a resume's retries under way go on.
    @Test func anIntentsPlayDuringAResumesRetriesLeavesThemGoing() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.2)
        let play = CommandTask { try await harness.coordinator.play(retryingRefusal: false) }
        await harness.waitUntil { harness.session.activations == 3 }
        await harness.settle()
        let retry = try #require(harness.coordinator.activationRetry)
        #expect(retry.purpose == .resume)
        #expect(retry.deadline == 100.5)
        #expect(retry.play == nil)
        harness.session.fail(with: nil)
        await harness.advance(to: 100.5)
        await #expect(throws: Self.refusedError) { try await play.value(harness) }
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    // MARK: - Commands end the retries

    /// Every in-app command but a play ends the retries before it runs (`command`): a seek
    /// while a resume is retried leaves playback paused.
    @Test func aSeekDuringTheRetriesEndsThem() async throws {
        let harness = try await refusedResume()
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        #expect(harness.coordinator.activationRetry == nil)
        harness.session.fail(with: nil)
        for time in [100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .activationRetryCanceled).count == 1)
        // The pause's task only: the retries' is ended.
        #expect(harness.tasks.held.count == 1)
        #expect(harness.coordinator.activationRetryTask == nil)
    }

    /// The same for a command that cannot fail (`infallibleCommand`).
    @Test func aSpeedChangeDuringTheRetriesEndsThem() async throws {
        let harness = try await refusedResume()
        await harness.coordinator.setRate(1.5)
        #expect(harness.coordinator.activationRetry == nil)
        harness.session.fail(with: nil)
        for time in [100.5, 101, 102] { await harness.advance(to: time) }
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .activationRetryCanceled).count == 1)
    }

    /// A play that starts during a resume's retries ends them: nothing gives up or reports
    /// later while it plays.
    @Test func aPlayThatStartsDuringTheRetriesEndsThem() async throws {
        let harness = try await refusedResume()
        await harness.advance(by: 0.2)
        harness.session.fail(with: nil)
        try await harness.coordinator.play()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.tasks.held.isEmpty)
        for time in [100.5, 101, 102, 104, 108, 115] { await harness.advance(to: time) }
        #expect(harness.session.activations == 3)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(entries(harness, .activationRetryGaveUp).isEmpty)
        #expect(entries(harness, .activationRetryCanceled).count == 1)
    }

    /// Stopping or closing the book ends the retries and their task.
    @Test func stopAndCloseDuringTheRetriesEndThem() async throws {
        let stopped = try await refusedResume()
        await stopped.coordinator.stop()
        #expect(stopped.coordinator.activationRetry == nil)
        #expect(everyTaskEndedOnce(stopped))
        let closed = try await refusedResume()
        await closed.coordinator.closeBook()
        #expect(closed.coordinator.activationRetry == nil)
        #expect(everyTaskEndedOnce(closed))
        for harness in [stopped, closed] {
            harness.session.fail(with: nil)
            await harness.advance(to: 101)
            #expect(harness.session.activations == 2)
        }
    }

    /// The toggle waits for a refused play's retries as `play()` does, and throws when they
    /// give up.
    @Test func aToggleWaitsForAPlaysRetries() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        let toggle = CommandTask { try await harness.coordinator.togglePlayPause() }
        await harness.waitUntil { harness.coordinator.activationRetry != nil }
        await harness.settle()
        await harness.advance(to: 100.5)
        #expect(harness.session.activations == 3)
        // Still waiting (many turns would let it finish if it did not wait).
        await harness.waitUntil { toggle.hasReturned }
        #expect(!toggle.hasReturned)
        await harness.advance(to: 101.5)
        await #expect(throws: Self.refusedError) { try await toggle.value(harness) }
        #expect(harness.coordinator.snapshot.lastError == Self.refusedError)
    }
}

/// A command the test starts in a task of its own (a play that waits for its retries).
/// `value(_:)` lets the main actor run a while for it and fails the test, rather than
/// hanging it, when the command never returns (an outcome nothing finishes, a retry that
/// never comes due).
@MainActor private final class CommandTask<Value> {
    private var result: Result<Value, any Error>?

    init(_ body: @escaping @MainActor () async throws -> Value) {
        Task { @MainActor in
            do { self.result = .success(try await body()) } catch { self.result = .failure(error) }
        }
    }

    /// Whether the command has returned (or thrown).
    var hasReturned: Bool { result != nil }

    /// What the command returned, or the error it threw.
    func value(_ harness: Harness, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Value {
        await harness.waitUntil { self.result != nil }
        return try #require(result, "The command never returned", sourceLocation: sourceLocation).get()
    }
}
