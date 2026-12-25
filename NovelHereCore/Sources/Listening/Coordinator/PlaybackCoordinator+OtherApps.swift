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

/// A single check after an interruption. Keep the short delay so a pause or
/// disconnect can cancel it. Never catch up after a prolonged suspension.
struct Rejoin {
    static let delay: TimeInterval = 0.3
    static let window: TimeInterval = 3
    let since: TimeInterval
    let isFromPhone: Bool
    let token: UInt64
    var deadline: TimeInterval { since + Self.delay }

    /// Whether the book may be heard on `route` beside the other app.
    func allows(_ route: AudioRoute) -> Bool {
        !route.ports.isEmpty && !route.isTwoWay && (isFromPhone || !route.ports.contains(.speaker))
    }
}

extension PlaybackCoordinator {
    /// `AVAudioSessionErrorCodeCannotInterruptOthers` (`'!int'`): a session that does not mix
    /// may not stop another app's audio from the background.
    static let cannotInterruptOthersCode = 560_557_684

    /// How long the other apps have to be silent before the book takes the output for itself:
    /// a player is silent between two songs too, and would not go on after them.
    static let claimDelaySeconds: TimeInterval = 5

    /// The `code` of `backgroundTaskBegan` / `Ended` / `Expired` for the task for the single check.
    static let rejoinTaskCode = 2

    // MARK: - Activating

    /// Activates the session as `SessionSharing` says.
    func activateSession(rejoins: Bool = false) async throws(PlaybackError) {
        // The interruption check already confirmed primary audio. Do not sample it twice.
        let mixes = rejoins ? true : await sharing().mixes
        do throws(PlaybackError) {
            try await activateSession(mixing: mixes)
        } catch {
            // The other app was not heard, but its session is there: beside it.
            guard !mixes, preferences.playsWithOtherApps,
                  error == .sessionActivationFailed(code: Self.cannotInterruptOthersCode)
            else { throw error }
            try await activateSession(mixing: true)
        }
        if rejoins, let rejoin, !rejoin.allows(await dependencies.session.route()) {
            // Activation itself can move the output. Stop before starting the renderer.
            await deactivateSession()
            throw .gaveWay
        }
        interruptedSince = nil
    }

    private func activateSession(mixing: Bool) async throws(PlaybackError) {
        do throws(AudioSessionError) {
            try await dependencies.session.activate(mixesWithOthers: mixing)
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

    private func sharing() async -> SessionSharing {
        SessionSharing(
            isAllowed: preferences.playsWithOtherApps, other: await dependencies.session.otherAudio(),
            isInBackground: isInBackground, isMixing: isMixing, isInterrupted: interruptedSince != nil)
    }

    // MARK: - The output for the book alone

    /// NovelHere came to the foreground, or another app's audio stopped while it is there: a
    /// book that mixes takes the output, and with it the Lock Screen and the headphones'
    /// buttons, once the others stayed silent for `claimDelaySeconds`.
    func claimAudioSoon() {
        guard !isInBackground, isMixing, lifecycle.phase == .playing else { return }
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
        var sharing = await sharing()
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
    func beginRejoin(after reason: Int?) async {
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
        rejoin = Rejoin(since: since, isFromPhone: mayResumeOnSpeaker, token: token)
        armTimer()
    }

    /// Check once. If the other app is silent or activation fails, leave the book
    /// interrupted until the user presses Play or the system resumes it.
    func runDueRejoin() async {
        guard let pending = rejoin, pending.deadline <= now else { return }
        guard now < pending.since + Rejoin.window, lifecycle.phase == .interrupted(userPaused: false) else {
            await endRejoin()
            return
        }
        let other = await dependencies.session.otherAudio()
        let route = await dependencies.session.route()
        let seconds = now - pending.since
        record(.otherAudioChecked, code: other.rawValue, seconds: seconds, route: route, attempt: 1)
        guard pending.allows(route), other == .primary else {
            await endRejoin(checked: true)
            return
        }
        let play = interruptedPlay
        do throws(PlaybackError) {
            // A successful transition also releases the background task.
            try await perform(.rejoin)
        } catch {
            await endRejoin(checked: true)
            return
        }
        interruptedPlay = nil
        record(.rejoinedOtherAudio, seconds: seconds, attempt: 1)
        lastError = nil
        await resumeAfterInterruption(forPlay: play != nil)
        if play != nil { await carryOutRefusedPlay() }
    }

    func endRejoin(checked: Bool = false) async {
        guard let ended = rejoin else { return }
        rejoin = nil
        armTimer()
        if lifecycle.phase != .playing { record(.rejoinEnded, code: checked ? 1 : 0, seconds: now - ended.since) }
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
