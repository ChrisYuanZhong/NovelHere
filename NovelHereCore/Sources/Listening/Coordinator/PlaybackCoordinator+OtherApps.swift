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
    /// The book joins the app that interrupted it (`Rejoin`).
    var rejoins = false

    var mixes: Bool {
        guard isAllowed else { return false }
        return other == .primary || rejoins || (isInBackground && (isMixing || isInterrupted))
    }
}

/// Playback another app's audio interrupted while Play with Other Apps is on: the book looks
/// at what the other apps play and goes on together with them.
///
/// iOS does not say what interrupted the book. Music and videos, but also a phone call,
/// Siri, an alarm and a navigation prompt interrupt a session that does not mix. So:
/// - The book joins as soon as another app plays primary audio, which leaves out a
///   navigation prompt.
/// - It never joins while the output is a conversation's (`AudioRoute.isTwoWay`: a call),
///   and the system refuses a session that a call or Siri outranks; a refusal leaves the
///   interruption as it is.
/// - At the last look it joins in any case: a game or a video that loads in silence.
/// - It never moves to the phone's own speaker: a car or headphones that went away can
///   arrive as an interruption (its reason says so), and end the listening as a pause does.
/// - Only a session that did not mix is interrupted by another app's audio, so a book that
///   mixed already waits for the interruption's end by the usual rules.
///
/// The looks hold a background task, as an activation's retries do (`ActivationRetry`), and
/// end when the interruption ends, with any command, and with their time.
struct Rejoin {
    /// When the book looks, counted from the interruption's beginning. The other app is
    /// heard within a moment; the later looks are for one that loads first.
    static let schedule: [TimeInterval] = [0.3, 1, 2, 4, 8, 12]
    /// A look not made by then (the process was suspended in between) is not made late.
    static let window: TimeInterval = 15

    /// When the interruption began (listening clock).
    let since: TimeInterval
    /// The book was heard from the phone itself.
    let isFromPhone: Bool
    /// Looks made so far.
    var looks = 0
    /// When the next look is due.
    var deadline: TimeInterval
    /// Names these looks to their background task's expiration handler.
    let token: UInt64

    init(since: TimeInterval, isFromPhone: Bool, token: UInt64) {
        self.since = since
        self.isFromPhone = isFromPhone
        self.token = token
        deadline = since + (Self.schedule.first ?? 0)
    }

    /// Whether the book may be heard on `route` beside the other app.
    func allows(_ route: AudioRoute) -> Bool {
        !route.isTwoWay && (isFromPhone || !route.isPhoneSpeaker)
    }

    /// The first look after `time`; nil past the last one.
    func nextLook(after time: TimeInterval) -> TimeInterval? {
        Self.schedule.lazy.map { since + $0 }.first { $0 > time }
    }
}

extension PlaybackCoordinator {
    /// `AVAudioSessionErrorCodeCannotInterruptOthers` (`'!int'`): a session that does not mix
    /// may not stop another app's audio from the background.
    static let cannotInterruptOthersCode = 560_557_684

    /// How long the other apps have to be silent before the book takes the output for itself:
    /// a player is silent between two songs too, and would not go on after them.
    static let claimDelaySeconds: TimeInterval = 5

    /// The `code` of `backgroundTaskBegan` / `Ended` / `Expired` for the task the looks hold.
    static let rejoinTaskCode = 2

    // MARK: - Activating

    /// Activates the session as `SessionSharing` says.
    func activateSession(rejoins: Bool = false) async throws(PlaybackError) {
        let mixes = await sharing(rejoins: rejoins).mixes
        do throws(PlaybackError) {
            try await activateSession(mixing: mixes)
        } catch {
            // The other app was not heard, but its session is there: beside it.
            guard !mixes, preferences.playsWithOtherApps,
                  error == .sessionActivationFailed(code: Self.cannotInterruptOthersCode)
            else { throw error }
            try await activateSession(mixing: true)
        }
        interruptedSince = nil
    }

    private func activateSession(mixing: Bool) async throws(PlaybackError) {
        do throws(AudioSessionError) {
            try await dependencies.session.activate(mixesWithOthers: mixing)
            isMixing = mixing
            record(
                .sessionActivated, route: await dependencies.session.route(), attempt: activationAttempt,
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

    private func sharing(rejoins: Bool = false) async -> SessionSharing {
        SessionSharing(
            isAllowed: preferences.playsWithOtherApps, other: await dependencies.session.otherAudio(),
            isInBackground: isInBackground, isMixing: isMixing, isInterrupted: interruptedSince != nil,
            rejoins: rejoins)
    }

    // MARK: - The output for the book alone

    /// NovelHere came to the foreground, or another app's audio stopped while it is there: a
    /// book that mixes takes the output, and with it the Lock Screen and the headphones'
    /// buttons, once the others stayed silent for `claimDelaySeconds`.
    func claimAudioSoon() {
        guard isMixing, lifecycle.phase == .playing else { return }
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
        let isFromPhone = await dependencies.session.route().isPhoneSpeaker
        rejoinTokens &+= 1
        let token = rejoinTokens
        rejoinTask = await dependencies.backgroundTasks.begin(onExpiration: { [weak self] in
            Task { @MainActor in await self?.rejoinTaskExpired(token) }
        })
        if rejoinTask != nil { record(.backgroundTaskBegan, code: Self.rejoinTaskCode) }
        rejoin = Rejoin(since: since, isFromPhone: isFromPhone, token: token)
        armTimer()
    }

    /// The look that is due (`performDueWork`).
    func runDueRejoin() async {
        guard var looking = rejoin, looking.deadline <= now else { return }
        guard now < looking.since + Rejoin.window, lifecycle.phase == .interrupted(userPaused: false) else {
            await endRejoin()
            return
        }
        looking.looks += 1
        rejoin = looking
        let next = looking.nextLook(after: now)
        let other = await dependencies.session.otherAudio()
        let route = await dependencies.session.route()
        record(
            .otherAudioChecked, code: other.rawValue, seconds: now - looking.since, route: route,
            attempt: looking.looks)
        if looking.allows(route), other == .primary || next == nil, await joinOtherAudio(looking) { return }
        guard let next else {
            await endRejoin()
            return
        }
        looking.deadline = next
        rejoin = looking
        armTimer()
    }

    /// Goes on together with the other app, as an interruption's end that resumes does;
    /// false when the system refused.
    private func joinOtherAudio(_ looking: Rejoin) async -> Bool {
        let seconds = now - looking.since
        // A play the system refused before the interruption is carried out now.
        let play = interruptedPlay
        do throws(PlaybackError) {
            try await perform(.rejoin)
        } catch {
            return false
        }
        interruptedPlay = nil
        record(.rejoinedOtherAudio, seconds: seconds, attempt: looking.looks)
        lastError = nil
        await resumeAfterInterruption(forPlay: play != nil)
        if play != nil { await carryOutRefusedPlay() }
        return true
    }

    /// No more looks, and their background task ends.
    func endRejoin() async {
        guard let ended = rejoin else { return }
        rejoin = nil
        armTimer()
        if lifecycle.phase != .playing { record(.rejoinEnded, code: ended.looks, seconds: now - ended.since) }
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
