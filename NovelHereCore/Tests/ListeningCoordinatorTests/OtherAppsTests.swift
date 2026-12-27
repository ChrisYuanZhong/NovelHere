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

    @Test(arguments: [false, true], [OtherAudio.none, .mixable, .primary])
    func immediateMixedResumeRegardlessOfBackgroundOrder(backgroundFirst: Bool, other: OtherAudio) async throws {
        let harness = try await playing()
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        if backgroundFirst { await harness.coordinator.handle(.enteredBackground) }
        harness.session.setOtherAudio(other)
        let reads = harness.session.otherAudioReads
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.snapshot.state == .playing)
        if !backgroundFirst { await harness.coordinator.handle(.enteredBackground) }
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.advance(by: 6)
        #expect(harness.session.modes == [false, true])
        #expect(harness.session.otherAudioReads == reads)
        #expect(harness.tasks.held.isEmpty)
        #expect(entries(harness, .rejoinedOtherAudio).count == 1)
    }

    @Test(arguments: [false, true])
    func manualPauseWins(before: Bool) async throws {
        let harness = try await playing()
        if before { await harness.coordinator.pause() }
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        if !before { await harness.coordinator.pause() }
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.advance(by: 6)
        #expect(harness.session.modes == (before ? [false] : [false, true]))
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

    @Test(arguments: [2.0, 780.0])
    func remoteResumeKeepsTheNextPauseDespiteStaleAudioHints(seconds: Double) async throws {
        let harness = try await playing()
        harness.session.setRoute(.init(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.handle(.remoteCommand(.pause))
        await harness.advance(by: seconds)
        harness.session.setOtherAudio(.primary)
        await harness.coordinator.handle(.remoteCommand(.play))
        try #require(!harness.queue.isEmpty)
        await harness.play(item: 0)
        #expect(harness.session.modes == [false, false])
        #expect(!harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
        await harness.coordinator.handle(.remoteCommand(.pause))
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func systemToggleStillMixesDuringACall() async throws {
        let harness = try await playing()
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        await harness.coordinator.handle(.remoteCommand(.togglePlayPause))
        #expect(harness.session.modes == [false, true])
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

    @Test(arguments: [false, true])
    func voiceInteractionBlocksAutomaticButAllowsManualMix(toggle: Bool) async throws {
        let harness = try await playing()
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan(.init(source: 2, reason: 0)))
        await harness.advance(by: 8)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
        if toggle { try await harness.coordinator.togglePlayPause() }
        else { _ = try await harness.coordinator.play() }
        #expect(harness.session.modes == [false, true])
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test(arguments: [false, true])
    func startingABookDuringACallRespectsTheMixSetting(enabled: Bool) async throws {
        let harness = Harness(preferences: ListeningPreferences(playsWithOtherApps: enabled))
        harness.session.setSpeechDeferred(true)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.session.modes == [enabled])
    }

    @Test func manualResumeOnTwoWayRouteDoesNotClaimExclusiveAudio() async throws {
        let harness = try await playing()
        await harness.coordinator.pause()
        await harness.advance(by: 8)
        harness.session.setRoute(AudioRoute(ports: [.bluetoothHFP]))
        try await harness.coordinator.togglePlayPause()
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.session.modes == [false, true])
    }

    @Test func explicitPauseDuringAnInterruptionPreventsLaterResumption() async throws {
        let harness = try await playing()
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.coordinator.pause()
        harness.session.setSpeechDeferred(false)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func aCallBeginningDuringActivationPreventsRendering() async throws {
        let harness = try await playing()
        harness.renderer.clearCalls()
        harness.session.hold()
        let task = Task { @MainActor in await harness.coordinator.handle(.interruptionBegan()) }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.session.setSpeechDeferred(true)
        harness.session.release()
        await task.value
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.session.deactivations == 1)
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
        harness.session.setOtherAudio(.primary)
        harness.renderer.failPlay(with: .engineStartFailed(code: 2_003_329_396))
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.session.deactivations == 1)
        harness.renderer.failPlay(with: nil)
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func offMusicStopsTheBook() async throws {
        let harness = try await interrupted(by: .primary, ListeningPreferences())
        await harness.advance(by: 6)
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(entries(harness, .otherAudioChecked).isEmpty)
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

    @Test func aLaterDisconnectStopsMixedPlaybackAndSystemResume() async throws {
        let harness = try await interrupted(by: .primary)
        await harness.coordinator.handle(.interruptionBegan(SessionDeactivation(source: 2, reason: 4)))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false, true])
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// A phone call: the output is a conversation's when checked.
    @Test func theBookNeverJoinsACall() async throws {
        for port in [AudioPort.receiver, .bluetoothHFP] {
            let harness = try await playing()
            harness.session.setRoute(AudioRoute(ports: [port]))
            await harness.coordinator.handle(.interruptionBegan())
            #expect(harness.session.modes == [false])
            #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
            #expect(harness.tasks.held.isEmpty)
            #expect(entries(harness, .rejoinEnded).map(\.code) == [0])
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
        #expect(harness.session.modes == [false])
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: reason == 4))
        #expect(harness.tasks.held.isEmpty)
    }

    @Test(arguments: [false, true])
    func headphonesLostDuringSystemResume(retrying: Bool) async throws {
        let harness = try await playing()
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.setSpeechDeferred(false)
        if retrying {
            harness.session.fail(with: .activationFailed(code: PlaybackCoordinator.cannotStartPlayingCode))
            await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
            harness.session.fail(with: nil)
        }
        harness.renderer.clearCalls()
        harness.session.hold()
        let task = Task { @MainActor in
            if retrying { await harness.advance(by: 0.5) }
            else { await harness.coordinator.handle(.interruptionEnded(shouldResume: true)) }
        }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        harness.session.release()
        await task.value
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.activationRetry == nil)
    }

    @Test func delayedSystemResumeStillChecksForOtherAudio() async throws {
        let harness = try await beside()
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.setSpeechDeferred(false)
        harness.session.setOtherAudio(.none)
        harness.session.fail(with: .activationFailed(code: PlaybackCoordinator.cannotStartPlayingCode))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        harness.session.fail(with: nil)
        await harness.advance(by: 0.5)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.isMixing)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds)
        #expect(!harness.coordinator.isMixing)
        #expect(entries(harness, .audioClaimed).count == 1)
    }

    @Test(arguments: [false, true])
    func backgroundTransitionDuringRecovery(recommended: Bool) async throws {
        let harness = try await beside()
        await harness.coordinator.handle(.enteredForeground)
        harness.session.setOtherAudio(.none)
        if recommended { await harness.coordinator.handle(.interruptionEnded(shouldResume: true)) }
        await harness.coordinator.handle(.otherAudioStopped)
        await harness.advance(by: 1)
        await harness.coordinator.handle(.enteredBackground)
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds - 1)
        #expect(harness.coordinator.isMixing == !recommended)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func headphonesLostDuringActivationNeverRenderToSpeaker() async throws {
        let harness = try await playing()
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP]))
        await harness.coordinator.handle(.routeChanged(.other))
        harness.renderer.clearCalls()
        harness.session.hold()
        let task = Task { @MainActor in await harness.coordinator.handle(.interruptionBegan()) }
        await harness.waitUntil { harness.session.heldCount == 1 }
        harness.session.setRoute(AudioRoute(ports: [.speaker]))
        harness.session.release()
        await task.value
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.session.deactivations == 1)
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// A call on the speaker outranks the book: the refusal shows nothing and leaves the
    /// interruption as it is.
    @Test func aRefusedJoinLeavesTheInterruption() async throws {
        let harness = try await playing()
        harness.renderer.clearCalls()
        harness.session.refuse(mixing: true, with: .activationFailed(code: 561_017_449))
        await harness.coordinator.handle(.interruptionBegan())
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

    @Test func refusedAutomaticMixRestoresExclusiveConfigurationWithoutActivating() async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        harness.log.clear()
        harness.session.refuse(mixing: true, with: .activationFailed(code: PlaybackCoordinator.cannotInterruptOthersCode))
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.log.all.filter { $0.hasPrefix("session.") } == ["session.activate(mixing)", "session.restoreExclusive"])
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [true, false])
        #expect(!harness.coordinator.isMixing)
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    @Test func callInterruptingMixedPlaybackWaitsForSystemResume() async throws {
        let harness = try await beside()
        harness.session.setSpeechDeferred(true)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.session.modes == [false, true])
        harness.session.setSpeechDeferred(false)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.session.modes == [false, true, true])
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    // MARK: - The output for the book alone

    /// Playing beside music in the background.
    private func beside() async throws -> Harness {
        let harness = try await interrupted(by: .primary)
        try #require(harness.coordinator.isMixing)
        return harness
    }

    @Test func returningAfterVideoPausesReclaimsNowPlayingImmediately() async throws {
        let harness = try await beside()
        // The video stopped on Home without an interruption-end or stop notification.
        harness.session.setOtherAudio(.none)
        let published = harness.nowPlaying.infos.count
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.pendingClaim == nil)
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
        #expect(harness.coordinator.pendingClaim == nil)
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

    @Test(arguments: [false, true], [false, true])
    func systemResumeAfterRefusedRejoinRechecksOwnership(alreadyMixed: Bool, otherResumed: Bool) async throws {
        let harness = try await playing()
        await harness.coordinator.handle(.enteredBackground)
        if alreadyMixed { await harness.coordinator.handle(.interruptionBegan()) }
        let refusal = AudioSessionError.activationFailed(code: PlaybackCoordinator.cannotInterruptOthersCode)
        harness.session.refuse(mixing: true, with: refusal)
        await harness.coordinator.handle(.interruptionBegan())
        #expect(harness.coordinator.lifecycle.phase == .interrupted(userPaused: false))
        #expect(harness.log.all.contains("session.restoreExclusive") == !alreadyMixed)
        harness.session.refuse(mixing: true, with: nil)
        // The timer can also block the first exclusive activation after dismissal.
        if !alreadyMixed { harness.session.refuse(mixing: false, with: refusal) }
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.isMixing)
        harness.session.refuse(mixing: false, with: nil)
        if otherResumed { harness.session.setOtherAudio(.primary) }
        await harness.advance(by: PlaybackCoordinator.claimDelaySeconds)
        #expect(harness.coordinator.isMixing == otherResumed)
        #expect(harness.coordinator.pendingClaim == nil)
        #expect(harness.coordinator.snapshot.state == .playing)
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
        #expect(harness.coordinator.pendingClaim == nil)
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
