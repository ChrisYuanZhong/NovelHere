import Foundation
import ListeningContracts

/// A resume or a play whose session activation the system refused with `'!pla'`
/// (`AVAudioSessionErrorCodeCannotStartPlaying`), tried again on the coordinator's clock.
///
/// In the owner's car (test build 9) two short interruptions ended with the system's
/// recommendation to resume, and each time the activation 0.2 s later failed with `'!pla'`
/// while CarPlay moved the output; a play a few seconds later failed the same way. The
/// refusal passes: players that try again play on. Only `'!pla'` is tried again; any other
/// failure (a call holding the audio, a renderer that will not start) pauses and reports
/// at once, as before.
///
/// - A resume (an interruption's end that resumes: the system's recommendation, or Resume
///   After Short Interruptions) is tried again 0.5, 1, 2, 4 and 8 s after the failure, and
///   0.3 s after any route change other than the output going away, until 15 s have passed.
///   Meanwhile playback is paused and ready (`LifecycleMachine` `playFailed` after an
///   interruption), so the decoded audio stays; `keepReadySeconds` (20 s) outlasts the
///   retries.
/// - A play command is tried again 0.5 and 1.5 s after the failure, then reports it; the
///   command waits for that (`PlaybackCoordinator.play()`, `togglePlayPause()`). An App
///   Intent's play that can still come to the foreground is not tried again
///   (`play(retryingRefusal:)`): the intent's foreground fallback is the remedy, and the
///   intent's 5 s deadline also covers the launch.
/// - A play during a resume's retries does not end them: it tries at once, and when the
///   system refuses it with `'!pla'` too, the resume's retries go on for it, with the play's
///   own two retries added and never an earlier give-up (`takeOver`); the command waits for
///   them, and a remote play is reported failed only if they give up.
/// - Every retry holds a background task of its own from the first failure until it
///   succeeds, gives up or is let go, so the process is not suspended before the next try
///   (a play from a cold pause or a stop has no pause task to rely on, and a pause task can
///   end with the grace window). When the system expires it, the retries give up and report.
///
/// Any other command (pause, stop, seek, a track step, a remote pause...), the output going
/// away and closing the book end the retries. A new interruption during them is an
/// interruption of playback: the listener meant to listen, so its end resumes by the usual
/// rules (Resume After Short Interruptions included). A play waiting for them then returns
/// as committed, and is reported failed only if playback does not start after all
/// (`PlaybackCoordinator.interruptedPlay`).
struct ActivationRetry {
    enum Purpose: Equatable {
        /// An interruption's end that resumes.
        case resume
        /// A play command.
        case play

        /// When the retries are due, counted from the failure.
        var schedule: [TimeInterval] {
            switch self {
            case .resume: [0.5, 1, 2, 4, 8]
            case .play: [0.5, 1.5]
            }
        }

        /// When the retries give up, counted from the failure.
        var window: TimeInterval {
            switch self {
            case .resume: 15
            case .play: 3
            }
        }
    }

    /// What is retried, which sets the schedule, the give-up time and whether a route change
    /// brings a retry sooner (a resume's). A resume's retries a play takes over stay a
    /// resume's.
    let purpose: Purpose
    /// Only a system-recommended resume permits reclaiming controls in the background.
    var reclaimAfterResume = false
    /// When the first activation failed (listening clock).
    let since: TimeInterval
    /// When the retries are due (listening clock), in order.
    private(set) var due: [TimeInterval]
    /// When the retries give up. A retry not made by then (the process was suspended in
    /// between) is not made late.
    private(set) var givesUpAt: TimeInterval
    /// Retries made so far.
    var attempts = 0
    /// When the next retry is due; past the last one, when the retries give up.
    var deadline: TimeInterval
    /// The last failure: what is reported when the retries give up.
    var error: PlaybackError
    /// The play command the retries are for, if one asked: a play's own, or a resume's that
    /// a play refused with `'!pla'` too took over.
    private(set) var play: PlayRequest?
    /// Names these retries to their background task's expiration handler
    /// (`PlaybackCoordinator.activationRetryTask`).
    let token: UInt64

    init(_ purpose: Purpose, since: TimeInterval, error: PlaybackError, play: PlayRequest?, token: UInt64) {
        self.purpose = purpose
        self.since = since
        due = purpose.schedule.map { since + $0 }
        givesUpAt = since + purpose.window
        deadline = since
        self.error = error
        self.play = play
        self.token = token
    }

    /// The first scheduled retry after `time`; nil past the last one.
    func nextRetry(after time: TimeInterval) -> TimeInterval? {
        due.first { $0 > time && $0 < givesUpAt }
    }

    /// A play the system refused with `'!pla'` at `now` during these retries: they go on for
    /// it, keeping every retry and the give-up time they had and the route-change retries of
    /// a resume, with the play's own retries (0.5 and 1.5 s from now) added and its give-up
    /// time if that is later. Returns the play they were for until now, if any, which this
    /// one supersedes.
    mutating func takeOver(for request: PlayRequest, error: PlaybackError, now: TimeInterval) -> PlayRequest? {
        let superseded = play
        play = request
        reclaimAfterResume = false
        self.error = error
        due = (due + Purpose.play.schedule.map { now + $0 }).sorted()
        givesUpAt = max(givesUpAt, now + Purpose.play.window)
        // A retry due later (a route change's) stays; one that came due meanwhile is this
        // play's own try.
        let scheduled = nextRetry(after: now) ?? givesUpAt
        deadline = deadline > now ? min(deadline, scheduled) : scheduled
        return superseded
    }
}

/// A play command that waits for activation retries, or is reported when they give up.
struct PlayRequest {
    /// For the command that waits (`PlaybackCoordinator.play()`, `togglePlayPause()`); a
    /// remote command, answered at once, does not.
    let outcome: PlayOutcome
    /// The remote command's diagnostics code (`RemoteCommand.diagnosticCode`) when one
    /// asked, for `remoteCommandFailed`.
    let remoteCode: Int?
}

/// A play whose retries a new interruption ended (`PlaybackCoordinator.interruptedPlay`):
/// its command has returned as committed; it is reported failed (`error`) if playback does
/// not start when the interruption ends.
struct InterruptedPlay {
    let request: PlayRequest
    let error: PlaybackError
}

/// The outcome of a play that waits for its activation retries, for the caller that asked.
@MainActor
final class PlayOutcome {
    private var result: Result<PlayStart, PlaybackError>?
    private var waiters: [CheckedContinuation<Result<PlayStart, PlaybackError>, Never>] = []

    /// The first outcome counts; later ones are ignored.
    func finish(_ result: Result<PlayStart, PlaybackError>) {
        guard self.result == nil else { return }
        self.result = result
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: result) }
    }

    func value() async throws(PlaybackError) -> PlayStart {
        if let result { return try result.get() }
        let result = await withCheckedContinuation { waiters.append($0) }
        return try result.get()
    }
}

extension PlaybackCoordinator {
    /// `AVAudioSessionErrorCodeCannotStartPlaying` (`'!pla'`).
    static let cannotStartPlayingCode = 561_015_905

    /// A route change while a resume is retried brings the next retry to this soon after it:
    /// the refusal came while CarPlay moved the output, which a route change ends.
    static let routeChangeRetrySeconds: TimeInterval = 0.3

    /// The `code` of `backgroundTaskBegan` / `Ended` / `Expired` for the task an activation
    /// retry holds (nil for the pause's).
    static let activationRetryTaskCode = 1

    /// The system refused to start playing (`'!pla'`): worth trying again shortly.
    static func refusedToStartPlaying(_ error: PlaybackError) -> Bool {
        if case .sessionActivationFailed(let code) = error { return code == cannotStartPlayingCode }
        return false
    }

    /// After the first failure of a resume or a play (`play`: the command that asked): when
    /// it is `'!pla'`, schedules the first retry, holding a background task while the
    /// retries last, and returns true; otherwise returns false, and the caller reports. A
    /// play during a resume's retries takes them over (`ActivationRetry.takeOver`); a play
    /// waiting for them until now returns as committed.
    func beginActivationRetry(
        _ purpose: ActivationRetry.Purpose, for play: PlayRequest? = nil, after error: PlaybackError
    ) async -> Bool {
        guard Self.refusedToStartPlaying(error) else { return false }
        if purpose == .play, let play, var resuming = activationRetry, resuming.purpose == .resume {
            let superseded = resuming.takeOver(for: play, error: error, now: now)
            activationRetry = resuming
            superseded?.outcome.finish(.success(playStart))
            record(.activationRetryScheduled, code: resuming.attempts + 1, seconds: resuming.deadline - resuming.since)
            armTimer()
            return true
        }
        await cancelActivationRetry()
        activationRetryTokens &+= 1
        var retry = ActivationRetry(purpose, since: now, error: error, play: play, token: activationRetryTokens)
        guard let first = retry.nextRetry(after: retry.since) else { return false }
        retry.deadline = first
        activationRetryTask = await beginActivationRetryTask(retry.token)
        activationRetry = retry
        record(.activationRetryScheduled, code: 1, seconds: first - retry.since)
        armTimer()
        return true
    }

    /// The play retry a command just began or took over, for the command to wait for.
    var pendingPlayOutcome: PlayOutcome? {
        activationRetry?.play?.outcome
    }

    /// A route change other than the output going away: a resume being retried is tried
    /// again `routeChangeRetrySeconds` later, unless a retry comes sooner anyway.
    func retrySoonAfterRouteChange() {
        guard var retry = activationRetry, retry.purpose == .resume else { return }
        let soon = now + Self.routeChangeRetrySeconds
        guard soon < retry.deadline, soon < retry.givesUpAt else { return }
        retry.deadline = soon
        activationRetry = retry
        record(.activationRetryScheduled, code: retry.attempts + 1, seconds: soon - retry.since)
        armTimer()
    }

    /// Ends the retries without trying again, and their background task, and forgets a play
    /// carried through an interruption: a command, the output going away, closing the book,
    /// and a new interruption (which then carries the retries' play on itself,
    /// `interruptedPlay`). A play waiting for them returns as committed (what the later
    /// command or the interruption's end does is what counts).
    func cancelActivationRetry() async {
        interruptedPlay = nil
        guard let retry = activationRetry else { return }
        activationRetry = nil
        armTimer()
        record(.activationRetryCanceled, code: retry.attempts, seconds: now - retry.since)
        retry.play?.outcome.finish(.success(playStart))
        await endActivationRetryTask()
    }

    /// The retry that is due (`performDueWork`): activates and starts again as the resume or
    /// the play did; on `'!pla'` the next one is scheduled, on anything else, or when the
    /// time is up, the retries give up and the failure is reported.
    func runDueActivationRetry() async {
        guard var retry = activationRetry, retry.deadline <= now else { return }
        guard now < retry.givesUpAt, lifecycle.phase != .playing, lifecycle.phase != .idle else {
            await giveUpActivationRetry(retry)
            return
        }
        retry.attempts += 1
        activationRetry = retry
        activationAttempt = retry.attempts
        do throws(PlaybackError) {
            try await perform(.play, requestedPlay: retry.play)
        } catch {
            activationAttempt = 0
            // A queued Pause ends an explicit Play at its turn. An unsafe output
            // cancels an automatic resume even if no disconnect event arrives.
            if error == .gaveWay {
                if retry.play == nil { await cancelActivationRetry() }
                return
            }
            retry.error = error
            guard Self.refusedToStartPlaying(error) else {
                await giveUpActivationRetry(retry)
                return
            }
            if let next = retry.nextRetry(after: now) {
                retry.deadline = next
                record(.activationRetryScheduled, code: retry.attempts + 1, seconds: next - retry.since)
            } else if retry.purpose == .resume {
                // No retry left on the schedule: a route change may still bring one.
                retry.deadline = retry.givesUpAt
            } else {
                await giveUpActivationRetry(retry)
                return
            }
            activationRetry = retry
            armTimer()
            return
        }
        activationAttempt = 0
        activationRetry = nil
        armTimer()
        record(.activationRetrySucceeded, code: retry.attempts, seconds: now - retry.since)
        await endActivationRetryTask()
        lastError = nil
        switch retry.purpose {
        case .resume:
            await resumeAfterInterruption(forPlay: retry.play != nil)
            if retry.reclaimAfterResume { claimAudioSoon(interruptionEnded: true) }
        case .play:
            // A change of pronunciations saved while the play was retried let go of the
            // chapters and read nothing, since nobody listened then (`receive`). Playback
            // goes on now, as at an interruption's end (`resumeAfterInterruption`): the
            // chapters in use are read first, waited for with the sign, so that what is
            // queued does not play with the playhead in a chapter that is not held.
            await readChaptersInUse()
            await resumeAudio(isPlay: true)
        }
        if retry.play != nil { await carryOutRefusedPlay() }
        retry.play?.outcome.finish(.success(playStart))
    }

    /// What a play does once the renderer runs, for a play the system refused first and
    /// that starts now (a retry, or the end of an interruption that came during them): the
    /// demand at once and the scheduler's play trigger.
    func carryOutRefusedPlay() async {
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true))
    }

    /// A play the system refused does not start after all: the snapshot shows the failure,
    /// a remote command is logged as failed, and a command still waiting throws.
    func reportFailedPlay(_ play: PlayRequest, error: PlaybackError) {
        lastError = error
        if let code = play.remoteCode { record(.remoteCommandFailed, code: code) }
        play.outcome.finish(.failure(error))
    }

    /// Playback stays paused and ready (until the grace ends), and the last failure is
    /// reported.
    private func giveUpActivationRetry(_ retry: ActivationRetry) async {
        activationRetry = nil
        armTimer()
        lastError = retry.error
        record(.activationRetryGaveUp, code: retry.attempts, seconds: now - retry.since)
        await endActivationRetryTask()
        if let play = retry.play { reportFailedPlay(play, error: retry.error) }
    }

    // MARK: - The retries' background task

    private func beginActivationRetryTask(_ token: UInt64) async -> BackgroundTaskID? {
        let task = await dependencies.backgroundTasks.begin(onExpiration: { [weak self] in
            Task { @MainActor in await self?.activationRetryTaskExpired(token) }
        })
        if task != nil { record(.backgroundTaskBegan, code: Self.activationRetryTaskCode) }
        return task
    }

    /// Ends the task the retries held, once: every way they end (success, give-up, cancel,
    /// the task's expiration) comes here, and the task is taken out before it is ended.
    private func endActivationRetryTask() async {
        guard let task = activationRetryTask else { return }
        activationRetryTask = nil
        await dependencies.backgroundTasks.end(task)
        record(.backgroundTaskEnded, code: Self.activationRetryTaskCode)
    }

    /// The system is about to end the app: the retries' task is ended at once, without
    /// waiting for the gate, and the retries give up inside it (no retry can run in a
    /// suspended process; the failure is reported now rather than at some later wake).
    private func activationRetryTaskExpired(_ token: UInt64) async {
        guard activationRetry?.token == token, activationRetryTask != nil else { return }
        record(.backgroundTaskExpired, code: Self.activationRetryTaskCode)
        await endActivationRetryTask()
        await gate.run {
            guard let retry = self.activationRetry, retry.token == token else { return }
            await self.giveUpActivationRetry(retry)
            await self.refreshOutputs()
        }
    }
}
