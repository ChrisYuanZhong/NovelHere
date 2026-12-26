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

/// Keep the fast first check, then sample only silence at whole seconds from
/// the interruption. Skip missed deadlines instead of replaying them in a burst.
struct Rejoin {
    static let delay: TimeInterval = 0.3
    static let window: TimeInterval = 5
    let since: TimeInterval
    let isFromPhone: Bool
    let token: UInt64
    let allowsSilentJoin: Bool
    // A negative recommendation can arrive before the video is detectable.
    // Finish the interruption as paused if the remaining checks find no primary audio.
    var endedWithoutResume = false
    var attempts = 0
    var offset = Self.delay
    var deadline: TimeInterval { since + offset }

    // Allow timer jitter on the final scheduled check, never a late first check.
    func isTimely(at time: TimeInterval) -> Bool {
        let elapsed = time - since
        return elapsed < Self.window || (offset == Self.window && elapsed < Self.window + 0.25)
    }

    mutating func scheduleNext(after time: TimeInterval) -> Bool {
        let next = (time - since).rounded(.down) + 1
        guard next <= Self.window else { return false }
        offset = next
        return true
    }

    /// Whether the book may be heard on `route` beside the other app.
    func allows(_ route: AudioRoute) -> Bool {
        !route.ports.isEmpty && !route.isTwoWay && (isFromPhone || !route.ports.contains(.speaker))
    }
}

extension PlaybackCoordinator {
    /// `AVAudioSessionErrorCodeCannotInterruptOthers` (`'!int'`): a session that does not mix
    /// may not stop another app's audio from the background.
    static let cannotInterruptOthersCode = 560_557_684

    /// Grace period for a stop hint while already in the foreground, e.g. between songs.
    static let claimDelaySeconds: TimeInterval = 5

    /// The `code` of `backgroundTaskBegan` / `Ended` / `Expired` for the bounded audio checks.
    static let rejoinTaskCode = 2

    // MARK: - Activating

    enum SessionStart { case automatic, rejoin, exclusiveFirst }

    // A long background pause can prevent a mixed engine from restarting.
    // Compare once at activation. No timer or audio change while paused.
    static let shortPauseSeconds: TimeInterval = 4

    func requestedSessionStart(at time: TimeInterval) -> SessionStart {
        guard preferences.playsWithOtherApps else { return .automatic }
        let pausedAt: TimeInterval?
        switch lifecycle.phase {
        case .pausedReady(let since), .pausedCold(let since): pausedAt = since
        case .interrupted: pausedAt = interruptedSince
        case .idle, .stopped, .playing: pausedAt = nil
        }
        guard let pausedAt, time - pausedAt > Self.shortPauseSeconds else { return .automatic }
        return .exclusiveFirst
    }

    func activateSession(start: SessionStart = .automatic) async throws(PlaybackError) {
        let mixes = switch start {
        case .automatic: await sharing(.audioBeforeActivation).mixes
        case .rejoin: true
        case .exclusiveFirst: false
        }
        // The interrupted engine was attached to exclusive output. Build against
        // the mixed session after activation without losing the queued sentence.
        if mixes && !isMixing { await dependencies.renderer.discardPausedGraph() }
        do throws(PlaybackError) {
            try await activateSession(mixing: mixes)
        } catch {
            // The other app was not heard, but its session is there: beside it.
            guard !mixes, preferences.playsWithOtherApps,
                  error == .sessionActivationFailed(code: Self.cannotInterruptOthersCode)
            else { throw error }
            try await activateSession(mixing: true)
        }
        if start == .rejoin, let rejoin, !rejoin.allows(await dependencies.session.route()) {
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
        claimDeadline = now + Self.claimDelaySeconds
        armTimer()
    }

    /// The book mixes and does not have to: it takes the output for itself. When the system
    /// refuses, it goes on as it was.
    ///
    /// - Parameter interruptionEnded: the system says that the interruption the book joined
    ///   is over: the other app gave the output back, so the book may take it in the
    ///   background too.
    func claimAudioIfAlone(interruptionEnded: Bool = false) async {
        claimDeadline = nil
        guard isMixing, lifecycle.phase == .playing else { return }
        var sharing = await sharing(.audioClaimChecked)
        if interruptionEnded { sharing.isInBackground = false }
        guard !sharing.mixes else { return }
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

    /// Playback was interrupted (`performHandle`): looks for the other app's audio.
    ///
    /// - Parameter reason: `SessionDeactivation.reason`; only another app's session (0, or
    ///   nil when the system gave none) is one to join.
    func beginRejoin(after reason: Int?, wasPlaying: Bool) async {
        guard preferences.playsWithOtherApps, !isMixing, reason ?? 0 == 0, let since = interruptedSince,
              lifecycle.phase == .interrupted(userPaused: false)
        else { return }
        await endRejoin()
        rejoinTokens &+= 1
        let token = rejoinTokens
        rejoinTask = await dependencies.backgroundTasks.begin(onExpiration: { [weak self] in
            Task { @MainActor in await self?.rejoinTaskExpired(token) }
        })
        if rejoinTask != nil { record(.backgroundTaskBegan, code: Self.rejoinTaskCode) }
        rejoin = Rejoin(
            since: since, isFromPhone: mayResumeOnSpeaker, token: token,
            allowsSilentJoin: wasPlaying && reason == 0)
        armTimer()
    }

    /// Retry detection only. Never retry an activation refusal or join a navigation prompt.
    func runDueRejoin() async {
        guard var pending = rejoin, pending.deadline <= now else { return }
        guard pending.isTimely(at: now), lifecycle.phase == .interrupted(userPaused: false) else {
            await endRejoin()
            return
        }
        let other = await dependencies.session.otherAudio()
        let route = await dependencies.session.route()
        let seconds = now - pending.since
        pending.attempts += 1
        rejoin = pending
        record(.otherAudioChecked, code: other.rawValue, seconds: seconds, route: route, attempt: pending.attempts)
        guard pending.allows(route), pending.isTimely(at: now) else {
            await endRejoin()
            return
        }
        // A paused video can activate and immediately release its session before
        // the first check. Only continue a book that was actually playing, in
        // mixed mode, on a safe route. Never infer playback from silence alone.
        let silentTakeover = other == .none && pending.allowsSilentJoin && isInBackground
            && interruptedPlay == nil && pending.attempts == 1 && seconds <= Rejoin.window
        if other == .none, !silentTakeover, pending.scheduleNext(after: now) {
            rejoin = pending
            armTimer()
            return
        }
        guard other == .primary || silentTakeover else {
            await endRejoin()
            return
        }
        let play = interruptedPlay
        do throws(PlaybackError) {
            // A successful transition also releases the background task.
            try await perform(.rejoin)
        } catch {
            await endRejoin()
            return
        }
        interruptedSince = nil
        interruptedPlay = nil
        record(.rejoinedOtherAudio, seconds: seconds, attempt: pending.attempts)
        lastError = nil
        await resumeAfterInterruption(forPlay: play != nil)
        if play != nil { await carryOutRefusedPlay() }
    }

    func endRejoin() async {
        guard let ended = rejoin else { return }
        rejoin = nil
        if ended.endedWithoutResume {
            interruptedSince = nil
            if case .interrupted = lifecycle.phase {
                try? await perform(.system(.interruptionEnded(shouldResume: false)))
            }
        }
        armTimer()
        if lifecycle.phase != .playing { record(.rejoinEnded, code: ended.attempts, seconds: now - ended.since) }
        await endRejoinTask()
    }

    /// The task is taken out before it is ended, so it ends once.
    private func endRejoinTask() async {
        guard let task = rejoinTask else { return }
        rejoinTask = nil
        await dependencies.backgroundTasks.end(task)
        record(.backgroundTaskEnded, code: Self.rejoinTaskCode)
    }

    /// The system is about to end the app: the task is ended at once, without waiting for
    /// the gate, and no look can run in a suspended process.
    private func rejoinTaskExpired(_ token: UInt64) async {
        guard rejoin?.token == token, rejoinTask != nil else { return }
        record(.backgroundTaskExpired, code: Self.rejoinTaskCode)
        await endRejoinTask()
        await gate.run {
            guard self.rejoin?.token == token else { return }
            await self.endRejoin()
            await self.refreshOutputs()
        }
    }
}
