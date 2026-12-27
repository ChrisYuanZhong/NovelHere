import Foundation
import ListeningContracts

/// Whether the book's session plays together with other apps' (Play with Other Apps,
/// decision 151), decided each time the session is activated.
///
/// iOS gives the Lock Screen, Control Center and the headphones' buttons only to an app
/// whose session does not mix, so the book mixes only while it has to: another app plays
/// primary audio (music, a video), or the book joins the app that interrupted it. Audio
/// that mixes by itself (a game's ambient sound, a navigation prompt) is no reason.
///
/// After a long pause, explicit Play takes priority and rechecks audio once the engine runs.
/// In the background the book does not take the output back by itself: the app in front may
/// be silent only for now (a paused game), and a session that does not mix would stop it.
struct SessionSharing: Equatable {
    /// The setting.
    var isAllowed: Bool
    var other: OtherAudio
    var isInBackground = false
    /// The session mixes now.
    var isMixing = false
    /// The system interrupted the book and has not said that it is over.
    var isInterrupted = false

    var mixes: Bool {
        guard isAllowed else { return false }
        return other == .primary || (isInBackground && (isMixing || isInterrupted))
    }
}

extension PlaybackCoordinator {
    /// `AVAudioSessionErrorCodeCannotInterruptOthers` (`'!int'`): a session that does not mix
    /// may not stop another app's audio from the background.
    static let cannotInterruptOthersCode = 560_557_684

    /// Grace period for a stop hint while already in the foreground, e.g. between songs.
    static let claimDelaySeconds: TimeInterval = 5

    // MARK: - Activating

    enum SessionStart { case automatic, systemResume, rejoin, manualMix, remoteExclusive, exclusiveFirst }

    // A long background pause can prevent a mixed engine from restarting.
    // Compare once at activation. No timer or audio change while paused.
    static let shortPauseSeconds: TimeInterval = 4

    func requestedSessionStart(at time: TimeInterval, remote: Bool) async -> SessionStart {
        guard preferences.playsWithOtherApps else { return .automatic }
        // Explicit playback may accompany a call or voice interaction, even after a long pause.
        if await dependencies.session.shouldDeferSpeech() { return .manualMix }
        if await dependencies.session.route().isTwoWay { return .manualMix }
        let pausedAt: TimeInterval?
        switch lifecycle.phase {
        case .pausedReady(let since), .pausedCold(let since): pausedAt = since
        case .interrupted: return .manualMix
        case .idle, .stopped, .playing: pausedAt = nil
        }
        // A system Play was routed to us while we owned Now Playing. Keep that
        // session for the next Pause even if an alarm left a stale audio hint.
        // Explicit mixed starts above and the cannot-interrupt fallback still win.
        if remote, !isMixing { return .remoteExclusive }
        guard let pausedAt, time - pausedAt > Self.shortPauseSeconds else { return .automatic }
        return .exclusiveFirst
    }

    func activateSession(start: SessionStart = .automatic) async throws(PlaybackError) {
        let mixes = switch start {
        case .automatic, .systemResume: await sharing(.audioBeforeActivation).mixes
        case .rejoin, .manualMix: true
        case .remoteExclusive, .exclusiveFirst: false
        }
        // The interrupted engine was attached to exclusive output. Build against
        // the mixed session after activation without losing the queued sentence.
        if mixes && !isMixing { await dependencies.renderer.discardPausedGraph() }
        do throws(PlaybackError) {
            try await activateSession(mixing: mixes)
        } catch {
            // iOS can accept the category change but deny activation during an alarm.
            // Restore the interrupted book's configuration without starting playback.
            if start == .rejoin, !isMixing {
                await dependencies.session.restoreExclusiveConfiguration(diagnostics: dependencies.diagnostics)
            }
            // The other app was not heard, but its session is there: beside it.
            guard !mixes, preferences.playsWithOtherApps,
                  error == .sessionActivationFailed(code: Self.cannotInterruptOthersCode)
            else { throw error }
            try await activateSession(mixing: true)
        }
        // Activation may have moved headphones to the speaker before iOS delivers
        // the disconnect notification. Check again before any automatic rendering.
        if start == .systemResume, preferences.playsWithOtherApps,
           !safeResumeOutput(await dependencies.session.route()) {
            await deactivateSession()
            throw .gaveWay
        }
        if start == .rejoin, !(await mayRejoin(on: dependencies.session.route())) {
            // Activation itself can move the output. Stop before starting the renderer.
            await deactivateSession()
            throw .gaveWay
        }
        // A failed rejoin must keep the original route protection for a later
        // system resume. Activation alone does not mean the engine started.
        if start != .rejoin { interruptedSince = nil }
    }

    private func checkedAudio(_ event: LifecycleDiagnostic.Event) async -> OtherAudio {
        let other = await dependencies.session.otherAudio()
        record(event, code: other.rawValue, mixes: isMixing)
        return other
    }

    /// Exclusive activation may already have paused the other app. Only switch
    /// if it is still audible. A refused exclusive start may already be mixing.
    func mixAfterRequestedStart() async throws(PlaybackError) {
        guard !isMixing, await checkedAudio(.audioAfterActivation) != .none else { return }
        do throws(PlaybackError) {
            try await activateSession(mixing: true)
        } catch {
            // setCategory may have succeeded before activation failed. Restore
            // the working session rather than abandoning the requested Play.
            do throws(PlaybackError) {
                try await activateSession(mixing: false)
            } catch {
                // The lifecycle returns to paused on failure. Don't leave the
                // renderer that already started running behind the paused UI.
                await dependencies.renderer.pause()
                throw error
            }
        }
        // A live category change can stop the engine. Preserve the queued audio.
        if !(await dependencies.renderer.isEngineRunning) { try await startRenderer() }
    }

    private func activateSession(mixing: Bool) async throws(PlaybackError) {
        do throws(AudioSessionError) {
            try await dependencies.session.activate(mixesWithOthers: mixing, diagnostics: dependencies.diagnostics)
            isMixing = mixing
            let route = await dependencies.session.route()
            wasPlayingOnSpeaker = route.ports == [.speaker]
            record(
                .sessionActivated, route: route, attempt: activationAttempt,
                mixes: mixing)
        } catch {
            switch error {
            case .activationFailed(let code):
                record(
                    .sessionActivationFailed, code: code, route: await dependencies.session.route(),
                    attempt: activationAttempt, mixes: mixing)
                throw .sessionActivationFailed(code: code)
            }
        }
    }

    private func sharing(_ event: LifecycleDiagnostic.Event) async -> SessionSharing {
        SessionSharing(
            isAllowed: preferences.playsWithOtherApps, other: await checkedAudio(event),
            isInBackground: isInBackground, isMixing: isMixing, isInterrupted: interruptedSince != nil)
    }

    // MARK: - The output for the book alone

    /// Recheck after a stop hint so a short gap between tracks keeps mixing.
    func claimAudioSoon(interruptionEnded: Bool = false) {
        guard interruptionEnded || !isInBackground, isMixing, lifecycle.phase == .playing else { return }
        // A coincident silence hint must not downgrade a system resume.
        if !interruptionEnded, pendingClaim?.interruptionEnded == true { return }
        pendingClaim = (now + Self.claimDelaySeconds, interruptionEnded)
        armTimer()
    }

    /// The book mixes and does not have to: it takes the output for itself. When the system
    /// refuses, it goes on as it was.
    ///
    /// - Parameter interruptionEnded: the system says that the interruption the book joined
    ///   is over: the other app gave the output back, so the book may take it in the
    ///   background too.
    func claimAudioIfAlone(interruptionEnded: Bool = false) async {
        pendingClaim = nil
        guard isMixing, lifecycle.phase == .playing else { return }
        var sharing = await sharing(.audioClaimChecked)
        if interruptionEnded { sharing.isInBackground = false }
        guard !sharing.mixes else { return }
        if sharing.isAllowed {
            if await dependencies.session.shouldDeferSpeech() { return }
            if await dependencies.session.route().isTwoWay { return }
        }
        do throws(PlaybackError) {
            do throws(PlaybackError) {
                try await activateSession(mixing: false)
            } catch {
                guard preferences.playsWithOtherApps else { throw error }
                try await activateSession(mixing: true)
                return
            }
            record(.audioClaimed, route: await dependencies.session.route())
            await publishNowPlaying(force: true)
        } catch {
            lastError = error
            await enterPausePath()
        }
    }

    // MARK: - Going on beside the app that interrupted

    func safeResumeOutput(_ route: AudioRoute) -> Bool {
        !route.ports.isEmpty && (mayResumeOnSpeaker || !route.ports.contains(.speaker))
    }

    private func mayRejoin(on route: AudioRoute) async -> Bool {
        guard safeResumeOutput(route), !route.isTwoWay else { return false }
        return !(await dependencies.session.shouldDeferSpeech())
    }

    /// One attempt inside the interruption handler. The interrupting session may
    /// be silent, and the app may not yet have received its background event.
    func rejoinIfSafe(_ deactivation: SessionDeactivation, route: AudioRoute) async {
        guard preferences.playsWithOtherApps, deactivation.source != 1,
              deactivation.reason ?? 0 == 0, lifecycle.phase == .interrupted(userPaused: false),
              let since = interruptedSince else { return }
        guard await mayRejoin(on: route) else {
            record(.rejoinEnded, code: 0, route: route)
            return
        }
        do throws(PlaybackError) {
            try await perform(.rejoin)
        } catch {
            record(.rejoinEnded, code: 1, route: await dependencies.session.route())
            return
        }
        interruptedSince = nil
        record(.rejoinedOtherAudio, seconds: now - since, attempt: 1)
        lastError = nil
        await resumeAfterInterruption(forPlay: false)
    }
}
