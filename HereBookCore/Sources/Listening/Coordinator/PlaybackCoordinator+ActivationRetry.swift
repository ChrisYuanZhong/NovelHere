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
///   interruption), so the decoded audio stays and the background task keeps the process
///   running; `keepReadySeconds` (20 s) outlasts the retries.
/// - A play command is tried again 0.5 and 1.5 s after the failure, then reports it; the
///   command waits for that (`PlaybackCoordinator.play()`, `togglePlayPause()`).
///
/// Any command (play, pause, stop, seek, a track step, a remote command...), a new
/// interruption, the output going away and closing the book end the retries. A new
/// interruption during a resume's retries is an interruption of playback: its end resumes
/// by the usual rules.
struct ActivationRetry {
    enum Purpose: Equatable {
        /// An interruption's end that resumes.
        case resume
        /// A play command; `remoteCode`: the remote command's diagnostics code
        /// (`RemoteCommand.diagnosticCode`) when one asked, for `remoteCommandFailed`.
        case play(remoteCode: Int?)
    }

    let purpose: Purpose
    /// When the first activation failed (listening clock).
    let since: TimeInterval
    /// Retries made so far.
    var attempts = 0
    /// When the next retry is due; past the last one, when the retries give up.
    var deadline: TimeInterval
    /// The last failure: what is reported when the retries give up.
    var error: PlaybackError
    /// A play's outcome, for the command that waits for it; nil for a resume.
    let outcome: PlayOutcome?

    /// When the retries are due, counted from the first failure.
    var schedule: [TimeInterval] {
        switch purpose {
        case .resume: [0.5, 1, 2, 4, 8]
        case .play: [0.5, 1.5]
        }
    }

    /// When the retries give up, counted from the first failure. A retry not made by then
    /// (the process was suspended in between) is not made late.
    var window: TimeInterval {
        switch purpose {
        case .resume: 15
        case .play: 3
        }
    }

    var givesUpAt: TimeInterval { since + window }

    /// The first scheduled retry after `time`; nil past the last one.
    func nextRetry(after time: TimeInterval) -> TimeInterval? {
        schedule.lazy.map { since + $0 }.first { $0 > time && $0 < givesUpAt }
    }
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

    /// The system refused to start playing (`'!pla'`): worth trying again shortly.
    static func refusedToStartPlaying(_ error: PlaybackError) -> Bool {
        if case .sessionActivationFailed(let code) = error { return code == cannotStartPlayingCode }
        return false
    }

    /// After the first failure of a resume or a play: when it is `'!pla'`, schedules the
    /// first retry and returns true; otherwise returns false, and the caller reports.
    func beginActivationRetry(_ purpose: ActivationRetry.Purpose, after error: PlaybackError) -> Bool {
        guard Self.refusedToStartPlaying(error) else { return false }
        cancelActivationRetry()
        let since = now
        var retry = ActivationRetry(
            purpose: purpose, since: since, deadline: since, error: error,
            outcome: purpose == .resume ? nil : PlayOutcome())
        guard let first = retry.nextRetry(after: since) else { return false }
        retry.deadline = first
        activationRetry = retry
        record(.activationRetryScheduled, code: 1, seconds: first - since)
        armTimer()
        return true
    }

    /// The play retry a command just began, for the command to wait for.
    var pendingPlayOutcome: PlayOutcome? {
        activationRetry?.outcome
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

    /// Ends the retries without trying again: a command, a new interruption, the output
    /// going away, closing the book. A play that waits for them returns: `superseded`, as
    /// committed (what the later command does is what counts); otherwise with its
    /// activation error.
    func cancelActivationRetry(superseded: Bool = true) {
        guard let retry = activationRetry else { return }
        activationRetry = nil
        record(.activationRetryCanceled, code: retry.attempts, seconds: now - retry.since)
        retry.outcome?.finish(superseded ? .success(playStart) : .failure(retry.error))
        armTimer()
    }

    /// The retry that is due (`performDueWork`): activates and starts again as the resume or
    /// the play did; on `'!pla'` the next one is scheduled, on anything else, or when the
    /// time is up, the retries give up and the failure is reported.
    func runDueActivationRetry() async {
        guard var retry = activationRetry, retry.deadline <= now else { return }
        guard now < retry.givesUpAt, lifecycle.phase != .playing, lifecycle.phase != .idle else {
            giveUpActivationRetry(retry)
            return
        }
        retry.attempts += 1
        activationRetry = retry
        activationAttempt = retry.attempts
        do throws(PlaybackError) {
            try await perform(.play)
        } catch {
            activationAttempt = 0
            retry.error = error
            guard Self.refusedToStartPlaying(error) else {
                giveUpActivationRetry(retry)
                return
            }
            if let next = retry.nextRetry(after: now) {
                retry.deadline = next
                record(.activationRetryScheduled, code: retry.attempts + 1, seconds: next - retry.since)
            } else if retry.purpose == .resume {
                // No retry left on the schedule: a route change may still bring one.
                retry.deadline = retry.givesUpAt
            } else {
                giveUpActivationRetry(retry)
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
        lastError = nil
        switch retry.purpose {
        case .resume:
            await resumeAfterInterruption()
        case .play:
            await resumeAudio()
            await sendDemand(force: true)
            await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true))
        }
        retry.outcome?.finish(.success(playStart))
    }

    /// Playback stays paused and ready (until the grace ends), and the last failure is
    /// reported.
    private func giveUpActivationRetry(_ retry: ActivationRetry) {
        activationRetry = nil
        armTimer()
        lastError = retry.error
        record(.activationRetryGaveUp, code: retry.attempts, seconds: now - retry.since)
        if case .play(let remoteCode?) = retry.purpose { record(.remoteCommandFailed, code: remoteCode) }
        retry.outcome?.finish(.failure(retry.error))
    }
}
