import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// Play with Other Apps (decision 151): the book has the output to itself while it is alone,
/// goes on beside another app's music, video or game, and takes the output back when it is
/// alone in the foreground again. The simulator does not arbitrate audio between apps, so
/// these rules run on the fake session, and a phone shows the rest.
@MainActor @Suite struct OtherAppsTests {
    private static let on = ListeningPreferences(playsWithOtherApps: true)

    private func playing(_ preferences: ListeningPreferences = on) async throws -> Harness {
        try await CoordinatorLifecycleTests.playing(preferences: preferences)
    }

    /// Playing in the background, then interrupted by an app that plays `other`.
    private func interrupted(by other: OtherAudio, _ preferences: ListeningPreferences = on) async throws -> Harness {
        let harness = try await playing(preferences)
        await harness.coordinator.handle(.enteredBackground)
        harness.session.setOtherAudio(other)
        await harness.coordinator.handle(.interruptionBegan())
        harness.renderer.clearCalls()
        return harness
    }

    private func entries(_ harness: Harness, _ event: LifecycleDiagnostic.Event) -> [LifecycleDiagnostic] {
        harness.diagnostics.events.compactMap { logged -> LifecycleDiagnostic? in
            if case .lifecycle(let entry) = logged { entry } else { nil }
        }.filter { $0.event == event }
    }

    @Test func controlTogglesTheLiveStateAfterAnotherPlayerAction() async throws {
        let harness = try await playing()
        let player = try #require(harness.coordinator)
        try await player.togglePlayPause()
        #expect(player.snapshot.state == .paused)
        _ = try await player.play()
        try await player.togglePlayPause()
        #expect(player.snapshot.state == .paused)
        try await player.togglePlayPause()
        #expect(player.snapshot.state == .playing)
        await player.pause()
        try await player.togglePlayPause()
        #expect(player.snapshot.state == .playing)
    }

    @Test(arguments: [false, true])
    func silentSessionTakeoverCanEndBeforeTheFirstCheck(ended: Bool) async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        if ended {
            await harness.advance(by: 0.028)
            await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        }
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.modes == [false, true])
        await harness.advance(by: 6)
        #expect(harness.session.modes == [false, true])
    }

    @Test(arguments: [false, true])
    func silentTakeoverCannotOverrideManualPause(before: Bool) async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        if before { await harness.coordinator.pause() }
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        if !before { await harness.coordinator.pause() }
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    // MARK: - The rule

    @Test func theBookMixesOnlyWhenItHasTo() {
        func mixes(
            _ other: OtherAudio, allowed: Bool = true, background: Bool = false, mixing: Bool = false,
            interrupted: Bool = false
        ) -> Bool {
            SessionSharing(
                isAllowed: allowed, other: other, isInBackground: background, isMixing: mixing,
                isInterrupted: interrupted).mixes
        }
        #expect(!mixes(.none))
        #expect(!mixes(.mixable))
        #expect(mixes(.primary))
        // In the background it never takes the output from an app that is silent for now.
        #expect(!mixes(.none, background: true))
        #expect(mixes(.none, background: true, mixing: true))
        #expect(mixes(.none, background: true, interrupted: true))
        #expect(!mixes(.none, mixing: true, interrupted: true))
        // Off, never.
        for other in [OtherAudio.none, .mixable, .primary] {
            #expect(!mixes(other, allowed: false, background: true, mixing: true, interrupted: true))
        }
    }

    // MARK: - Play

    @Test func alonePlaybackDoesNotMix() async throws {
        #expect(ListeningPreferences().playsWithOtherApps == false)
        let harness = try await playing()
        #expect(harness.session.modes == [false])
        #expect(!harness.coordinator.isMixing)
    }

    @Test func aFreshStartJoinsExistingMusic() async throws {
        let harness = Harness(preferences: Self.on)
        harness.session.setOtherAudio(.primary)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.session.modes == [true])
        #expect(harness.coordinator.snapshot.state != .paused)
    }

    @Test(arguments: [OtherAudio.primary, .mixable])
    func longPlayStartsExclusivelyThenJoinsAudioThatContinues(other: OtherAudio) async throws {
        let harness = try await playing()
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        harness.session.setOtherAudio(other)
        let initial = harness.log.all.count
        _ = try await harness.coordinator.play()
        let steps = harness.log.all.dropFirst(initial).filter { $0.hasPrefix("session.activate") || $0 == "renderer.play" }
        #expect(steps == ["session.activate", "renderer.play", "session.activate(mixing)"])
        #expect(entries(harness, .sessionActivated).last?.mixes == true)
    }

    @Test(arguments: [OtherAudio.none, .mixable, .primary])
    func traceAudioChangeWithoutChangingTheDecision(after: OtherAudio) async throws {
        let harness = try await playing()
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        harness.session.hold()
        let play = Task { @MainActor in try await harness.coordinator.play() }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.session.setOtherAudio(after)
        harness.session.release()
        _ = try await play.value
        #expect(entries(harness, .audioAfterActivation).last?.code == after.rawValue)
        #expect(harness.coordinator.isMixing == (after != .none))
        let reads = harness.session.otherAudioReads
        await harness.advance(by: 6)
        #expect(harness.session.otherAudioReads == reads)
    }

    @Test func musicPausedByExclusiveActivationLeavesTheBookExclusive() async throws {
        let harness = try await playing()
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        harness.session.setOtherAudio(.primary)
        harness.session.hold()
        let play = Task { @MainActor in try await harness.coordinator.play() }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.session.setOtherAudio(.none)
        harness.session.release()
        _ = try await play.value
        #expect(harness.session.modes == [false, false])
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func aRefusedMixDoesNotCancelSuccessfulPlayback() async throws {
        let harness = try await playing()
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        harness.session.setOtherAudio(.primary)
        harness.session.refuse(mixing: true, with: .activationFailed(code: 561_015_905))
        try await harness.coordinator.togglePlayPause()
        #expect(harness.session.modes == [false, false, true, false])
        #expect(!harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(await harness.renderer.isEngineRunning)
    }

    @Test(arguments: [0.5, 3.99, 4.0, 4.01, 8.0, 25.0], [false, true])
    func onlyLongPausesTakePriority(seconds: Double, toggle: Bool) async throws {
        let harness = try await beside()
        await harness.coordinator.pause()
        await harness.advance(by: seconds)
        #expect(harness.session.modes == [false, true])
        if toggle { try await harness.coordinator.togglePlayPause() }
        else { _ = try await harness.coordinator.play() }
        let expected = seconds > 4 ? [false, true, false, true] : [false, true, true]
        #expect(harness.session.modes == expected)
        // A cold resume queues fresh audio and plays when the renderer starts it.
        try #require(!harness.queue.isEmpty)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func releasingBuffersEarlyDoesNotTurnAShortPauseIntoALongOne() async throws {
        let harness = try await beside()
        await harness.coordinator.pause()
        harness.tasks.expireLast()
        await harness.waitUntil { harness.coordinator.lifecycle.phase.isPausedCold }
        await harness.advance(by: 2)
        try await harness.coordinator.togglePlayPause()
        #expect(harness.session.modes == [false, true, true])
    }

    @Test(arguments: [2.0, 8.0])
    func disabledMixingAlwaysResumesExclusively(seconds: Double) async throws {
        let harness = try await playing(ListeningPreferences())
        await harness.coordinator.pause()
        harness.session.setOtherAudio(.primary)
        await harness.advance(by: seconds)
        try await harness.coordinator.togglePlayPause()
        #expect(harness.session.modes == [false, false])
    }

    @Test func offAPlayStopsTheMusic() async throws {
        let harness = Harness()
        harness.session.setOtherAudio(.primary)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.session.modes == [false])
        #expect(entries(harness, .sessionActivated).last?.mixes == nil)
    }

    /// From the background the system refuses a session that would stop another app's: beside
    /// it then, in the same play.
    @Test func aPlayThatMayNotInterruptJoins() async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.pause()
        harness.session.refuse(
            mixing: false, with: .activationFailed(code: PlaybackCoordinator.cannotInterruptOthersCode))
        _ = try await harness.coordinator.play()
        #expect(harness.session.modes == [false, false, true])
        #expect(harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    @Test func offARefusalIsReported() async throws {
        let harness = try await playing(ListeningPreferences())
        await harness.coordinator.pause()
        harness.session.refuse(
            mixing: false, with: .activationFailed(code: PlaybackCoordinator.cannotInterruptOthersCode))
        await #expect(throws: PlaybackError.self) { try await harness.coordinator.play() }
        #expect(harness.session.modes == [false, false])
    }

    // MARK: - Another app interrupts

    @Test func onlyTheFirstMixCheckDefersThePausedControlState() async throws {
        let harness = try await interrupted(by: .none)
        #expect(harness.coordinator.snapshot.isCheckingForMix)
        await harness.advance(by: Rejoin.delay)
        #expect(!harness.coordinator.snapshot.isCheckingForMix)
        #expect(harness.coordinator.snapshot.state == .paused)
        harness.session.setOtherAudio(.primary)
        await harness.advance(by: 1)
        #expect(!harness.coordinator.snapshot.isCheckingForMix)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func theBookGoesOnBesideMusicThatInterrupts() async throws {
        let harness = try await interrupted(by: .primary)
        #expect(harness.tasks.held.count == 1)
        let reads = harness.session.otherAudioReads
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.otherAudioReads == reads + 1)
        #expect(harness.session.modes == [false, true])
        #expect(harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.isMixing)
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
        #expect(entries(harness, .otherAudioChecked).map(\.code) == [2])
        #expect(entries(harness, .rejoinedOtherAudio).map(\.attempt) == [1])
        #expect(entries(harness, .rejoinEnded).isEmpty)
    }

    @Test func earlyNegativeRecommendationStillChecksForDelayedVideo() async throws {
        let harness = try await interrupted(by: .none)
        await harness.advance(by: 0.041)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.advance(to: 100.31)
        #expect(harness.session.modes == [false])
        harness.session.setOtherAudio(.primary)
        await harness.advance(to: 101.01)
        #expect(entries(harness, .otherAudioChecked).map(\.code) == [0, 2])
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.renderer.calls.starts(with: [.discardPausedGraph, .prepare, .play]))
        #expect(harness.tasks.held.isEmpty)
    }

    @Test func earlyEndWithoutVideoFinishesPaused() async throws {
        let harness = try await interrupted(by: .none)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        for time in [100.31, 101, 102, 103, 104, 105] { await harness.advance(to: time) }
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.coordinator.interruptedSince == nil)
        #expect(harness.coordinator.lifecycle.phase.isPausedReady)
        #expect(harness.session.modes == [false])
    }

    @Test func pauseAfterEarlyEndCancelsDelayedVideo() async throws {
        let harness = try await interrupted(by: .primary)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.coordinator.pause()
        await harness.advance(by: 1)
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func explicitPlayRepairsAnEngineStoppedBehindTheCoordinator() async throws {
        let harness = try await beside()
        await harness.renderer.pause()
        harness.renderer.clearCalls()
        _ = try await harness.coordinator.play()
        #expect(harness.renderer.calls.contains(.play))
        #expect(await harness.renderer.isEngineRunning)
        #expect(harness.session.modes == [false, true, true])
    }

    @Test func aMixedEngineFailureReleasesTheSessionBeforeTheNextControlPlay() async throws {
        let harness = try await beside()
        try await harness.coordinator.togglePlayPause()
        await harness.advance(by: 8)
        harness.session.refuse(
            mixing: false, with: .activationFailed(code: PlaybackCoordinator.cannotInterruptOthersCode))
        harness.renderer.failPlay(with: .engineStartFailed(code: 2_003_329_396))
        await #expect(throws: PlaybackError.renderer(.engineStartFailed(code: 2_003_329_396))) {
            try await harness.coordinator.togglePlayPause()
        }
        #expect(harness.session.deactivations == 1)
        #expect(harness.coordinator.snapshot.state == .paused)
        harness.renderer.failPlay(with: nil)
        try await harness.coordinator.togglePlayPause()
        #expect(harness.session.modes == [false, true, false, true, false, true])
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    @Test func rejoiningOnlyConfirmsProgressWhenTheItemAdvances() async throws {
        let harness = try await beside()
        func resumed() -> Int {
            harness.diagnostics.events.filter {
                if case .playback(let event) = $0 { return event.event == .itemResumed }
                return false
            }.count
        }
        #expect(resumed() == 0)
        await harness.play(item: 0, atSeconds: 0.25)
        _ = await harness.coordinator.readPosition()
        _ = await harness.coordinator.readPosition()
        #expect(resumed() == 1)
    }

    @Test func aFailedMixedStartCannotResumeOnTheSpeakerAfterHeadphonesLeave() async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.setOtherAudio(.primary)
        harness.renderer.failPlay(with: .engineStartFailed(code: 2_003_329_396))
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.deactivations == 1)
        harness.renderer.failPlay(with: nil)
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func offMusicStopsTheBook() async throws {
        let harness = try await interrupted(by: .primary, ListeningPreferences())
        await harness.advance(by: Rejoin.window)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .otherAudioChecked).isEmpty)
    }

    /// A navigation prompt mixes with any app's audio: the book waits for its end as before,
    /// and keeps the output to itself.
    @Test func aNavigationPromptIsWaitedFor() async throws {
        let harness = try await interrupted(by: .mixable)
        for time in [100.3, 101, 102, 104] { await harness.advance(to: time) }
        #expect(harness.session.modes == [false])
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.session.modes == [false, false])
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(!harness.coordinator.isMixing)
        #expect(harness.tasks.held.isEmpty)
    }

    @Test(arguments: [OtherAudio.none, .mixable])
    func noPrimaryAudioWaitsForPermissionToResume(other: OtherAudio) async throws {
        let harness = try await interrupted(by: other)
        for time in [100.3, 101, 102, 103, 104, 105] { await harness.advance(to: time) }
        #expect(harness.tasks.held.isEmpty)
        #expect(entries(harness, .otherAudioChecked).count == (other == .none ? 6 : 1))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test(arguments: [1, 2, 3, 4, 5])
    func delayedVideoJoinsOnce(second: Int) async throws {
        let harness = try await interrupted(by: .none)
        await harness.advance(by: Rejoin.delay)
        #expect(harness.tasks.held.count == 1)
        for n in 1...5 {
            if n == second { harness.session.setOtherAudio(.primary) }
            await harness.advance(to: 100 + Double(n) + 0.025)
        }
        #expect(entries(harness, .otherAudioChecked).count == second + 1)
        #expect(entries(harness, .rejoinedOtherAudio).map(\.attempt) == [second + 1])
        #expect(harness.session.modes == [false, true])
        #expect(harness.tasks.held.isEmpty)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func delayedChecksSkipMissedSecondsAndStopAtFive() async throws {
        let harness = try await interrupted(by: .none)
        let reads = harness.session.otherAudioReads
        for time in [100.3, 103.5, 104, 105] { await harness.advance(to: time) }
        #expect(harness.tasks.held.isEmpty)
        harness.session.setOtherAudio(.primary)
        for time in [106.0, 108, 112, 160] { await harness.advance(to: time) }
        #expect(harness.session.otherAudioReads == reads + 4)
        #expect(harness.coordinator.snapshot.state == .paused)
        _ = try await harness.coordinator.play()
        #expect(harness.session.modes == [false, false, true])
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func anEmptyRouteDoesNotAuthorizeTheSpeaker() async throws {
        let harness = try await playing()
        harness.session.setRoute(AudioRoute(ports: []))
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.setOtherAudio(.primary)
        await harness.advance(to: 100.3)
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        await harness.advance(to: 101)
        await harness.advance(to: 102)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func theOutputCanChangeBeforeTheInterruptionArrives() async throws {
        let harness = try await playing()
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        harness.session.setOtherAudio(.primary)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.advance(to: 100.3)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func aLaterDisconnectCancelsRejoinAndSystemResume() async throws {
        let harness = try await interrupted(by: .primary)
        await harness.coordinator.handle(.interruptionBegan(SessionDeactivation(source: 2, reason: 4)))
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
        await harness.advance(to: 100.3)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
        _ = try await harness.coordinator.play()
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    /// A phone call: the output is a conversation's when checked.
    @Test func theBookNeverJoinsACall() async throws {
        for port in [AudioPort.receiver, .bluetoothHFP] {
            let harness = try await interrupted(by: .primary)
            harness.session.setRoute(AudioRoute(ports: [port]))
            await harness.advance(by: Rejoin.delay)
            #expect(harness.session.modes == [false])
            #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
            #expect(harness.coordinator.rejoin == nil)
            #expect(harness.tasks.held.isEmpty)
            #expect(entries(harness, .rejoinEnded).map(\.code) == [1])
            // The call's end resumes as before.
            harness.session.setOtherAudio(.none)
            await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
            await harness.settle()
            #expect(harness.coordinator.snapshot.state == .playing)
        }
    }

    /// The car went away, and iOS says so as an interruption: the book does not start again
    /// from the phone's speaker, whatever plays there.
    @Test(arguments: [2, 4]) func onlyAnotherAppsSessionIsJoined(reason: Int) async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        harness.session.setOtherAudio(.primary)
        await harness.coordinator.handle(.interruptionBegan(SessionDeactivation(source: 2, reason: reason)))
        #expect(harness.coordinator.rejoin == nil)
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: reason == 4))
        #expect(harness.tasks.held.isEmpty)
    }

    /// Headphones that went away during the interruption: the same.
    @Test func theBookNeverMovesToThePhonesSpeaker() async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        harness.session.setOtherAudio(.primary)
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        await harness.advance(by: Rejoin.delay)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
    }

    /// A call on the speaker outranks the book: the refusal shows nothing and leaves the
    /// interruption as it is.
    @Test func aRefusedJoinLeavesTheInterruption() async throws {
        let harness = try await interrupted(by: .primary)
        harness.session.refuse(mixing: true, with: .activationFailed(code: 561_017_449))
        await harness.advance(by: Rejoin.delay)
        #expect(harness.tasks.held.isEmpty)
        await harness.advance(by: 15)
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(!harness.renderer.calls.contains(.play))
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(!harness.coordinator.isMixing)
    }

    @Test func aPauseCancelsTheCheck() async throws {
        let harness = try await interrupted(by: .none)
        await harness.advance(by: Rejoin.delay)
        await harness.coordinator.pause()
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
        harness.session.setOtherAudio(.primary)
        await harness.advance(to: 101)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// Only a session that does not mix is interrupted by another app's audio: a call that
    /// interrupts a mixing book is waited for by the usual rules.
    @Test func aMixingBookDoesNotLook() async throws {
        let harness = try await interrupted(by: .primary)
        await harness.advance(by: Rejoin.delay)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.coordinator.rejoin == nil)
        await harness.advance(by: Rejoin.window)
        #expect(harness.session.modes == [false, true])
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.session.modes == [false, true, true])
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    /// The process was suspended before the check: nothing starts late.
    @Test func aLateLookIsNotMade() async throws {
        let harness = try await interrupted(by: .none)
        harness.session.setOtherAudio(.primary)
        await harness.advance(to: 100 + Rejoin.window)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
    }

    @Test func theSystemExpiresThePendingCheck() async throws {
        let harness = try await interrupted(by: .none)
        harness.tasks.expireLast()
        await harness.waitUntil { harness.coordinator.rejoin == nil }
        #expect(harness.coordinator.rejoin == nil)
        #expect(harness.tasks.held.isEmpty)
    }

    // MARK: - The output for the book alone

    /// Playing beside music in the background.
    private func beside() async throws -> Harness {
        let harness = try await interrupted(by: .primary)
        await harness.advance(by: Rejoin.delay)
        try #require(harness.coordinator.isMixing)
        return harness
    }

    @Test func returningAfterVideoPausesReclaimsNowPlayingImmediately() async throws {
        let harness = try await beside()
        // The video stopped on Home without an interruption-end or stop notification.
        harness.session.setOtherAudio(.none)
        let published = harness.nowPlaying.infos.count
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.claimDeadline == nil)
        #expect(harness.session.modes == [false, true, false])
        #expect(!harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
        // The Lock Screen shows the book again.
        #expect(harness.nowPlaying.infos.count > published)
        #expect(entries(harness, .audioClaimed).count == 1)
    }

    @Test func returningWithTheBookPausedDoesNotClaimOrResume() async throws {
        let harness = try await beside()
        await harness.coordinator.pause()
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .audioClaimed).isEmpty)
        #expect(harness.session.modes == [false, true])
    }

    /// Between two songs a player is silent for a moment.
    @Test func aGapBetweenTwoSongsKeepsTheMusic() async throws {
        let harness = try await beside()
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.claimDeadline == nil)
        #expect(harness.coordinator.isMixing)
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.otherAudioStopped)
        await harness.advance(by: 1)
        harness.session.setOtherAudio(.primary)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds)
        #expect(harness.session.modes == [false, true])
        let reads = harness.session.otherAudioReads
        await harness.advance(by: 60)
        #expect(harness.session.otherAudioReads == reads)
        // The music stops for good.
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.otherAudioStopped)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds - 0.1)
        #expect(harness.coordinator.isMixing)
        await harness.advance(by: 0.1)
        #expect(harness.session.modes == [false, true, false])
    }

    @Test func aSilentBackgroundAppKeepsControlUntilExplicitPlay() async throws {
        let harness = try await beside()
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.otherAudioStopped)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds)
        #expect(harness.session.modes == [false, true])
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        _ = try await harness.coordinator.play()
        #expect(harness.session.modes == [false, true, false])
    }

    /// The system says that the other app is done with the output: then in the background too.
    @Test func theInterruptionsEndGivesTheOutputBack() async throws {
        let harness = try await beside()
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds - 0.1)
        #expect(harness.session.modes == [false, true])
        await harness.advance(by: 0.1)
        #expect(harness.session.modes == [false, true, false])
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func newMusicDuringBackgroundGracePeriodKeepsMixing() async throws {
        let harness = try await beside()
        harness.session.setOtherAudio(.none)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.advance(by: 2)
        harness.session.setOtherAudio(.primary)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds)
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.claimDeadline == nil)
    }

    @Test func aRefusedClaimPlaysOn() async throws {
        let harness = try await beside()
        harness.session.setOtherAudio(.none)
        harness.session.refuse(mixing: false, with: .activationFailed(code: 1))
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.session.modes == [false, true, false, true])
        #expect(harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    // MARK: - The switch

    @Test func turnedOffWhilePlayingTheBookTakesTheOutputAtOnce() async throws {
        let harness = try await beside()
        await harness.coordinator.handle(.enteredForeground)
        await harness.coordinator.apply(ListeningPreferences())
        await harness.settle()
        #expect(harness.session.modes == [false, true, false])
        #expect(!harness.coordinator.isMixing)
    }

    @Test func turnedOffWhilePausedNothingStopsUntilPlay() async throws {
        let harness = try await beside()
        await harness.coordinator.handle(.enteredForeground)
        await harness.coordinator.pause()
        await harness.coordinator.apply(ListeningPreferences())
        await harness.settle()
        #expect(harness.session.modes == [false, true])
        _ = try await harness.coordinator.play()
        #expect(harness.session.modes == [false, true, false])
    }

    // MARK: - Book Volume

    @Test func bookVolumeCountsOnlyWithTheSwitch() async throws {
        let harness = Harness(preferences: ListeningPreferences(bookVolume: 6))
        await harness.start()
        #expect(!harness.renderer.calls.contains(.setBoost(6)))
        await harness.coordinator.apply(ListeningPreferences(playsWithOtherApps: true, bookVolume: 6))
        #expect(harness.renderer.calls.contains(.setBoost(6)))
        await harness.coordinator.apply(ListeningPreferences(playsWithOtherApps: true, bookVolume: -3))
        #expect(harness.renderer.calls.contains(.setBoost(-3)))
        await harness.coordinator.apply(ListeningPreferences(bookVolume: -3))
        #expect(harness.renderer.calls.contains(.setBoost(nil)))

        let next = Harness(preferences: ListeningPreferences(playsWithOtherApps: true, bookVolume: 6))
        await next.start()
        #expect(next.renderer.calls.contains(.setBoost(6)))
    }

    // MARK: - Samples

    @Test func aSampleFollowsTheSwitch() async throws {
        for (preferences, mixes) in [(Self.on, true), (ListeningPreferences(), false)] {
            let harness = Harness(preferences: preferences)
            harness.session.setOtherAudio(.primary)
            await harness.start()
            try await harness.coordinator.activateSessionForSample()
            #expect(harness.session.modes == [mixes])
            await harness.coordinator.releaseSessionAfterSample()
            #expect(harness.session.deactivations == 1)
            #expect(!harness.coordinator.isMixing)
        }
    }
}
