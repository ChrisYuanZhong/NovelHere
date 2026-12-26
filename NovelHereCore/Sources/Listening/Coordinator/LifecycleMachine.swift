import Foundation

/// PLAN 7's pause / suspension / resume lifecycle as a pure value: inputs in, effects out,
/// time passed in. The coordinator feeds it every command and `SystemEvent` and carries out
/// the effects in order; PLAN 12's "pause/resume state machine unit-tested with injected
/// events" runs against this type alone.
///
/// The rules it encodes (PLAN 7 "Lifecycle" and "Rules that prevent the failure"):
/// - Pause: save the position, publish paused, pause the renderer (`engine.pause()`, never
///   `stop()`), leave the session active, keep Now Playing and the command handlers, begin
///   one background task. After `keepReadySeconds` without audio: release decoded audio and
///   end the background task (before it expires).
/// - Play: activate the session, start the renderer and check `isEngineRunning` before
///   reporting playing; on failure stay paused and report, never trap.
/// - Interruption began while playing: remember "was playing"; a pause command during the
///   interruption sets "user paused"; on the end with `shouldResume`, resume only if it was
///   playing and not user-paused.
/// - A rejoin (Play with Other Apps, decision 151): playback interrupted by another app's
///   audio goes on beside it; refused, it stays interrupted.
/// - Media-services reset: rebuild the graph; an engine reset while paused never plays.
/// - Explicit stop, Stop Listening (the app's Stop, decision 68) and closing the book are
///   the only ways to deactivate the session and clear Now Playing.
/// - Every background task begun is ended, also on expiration.
///
/// Internal: the coordinator's implementer may reshape it; its tests are the acceptance.
struct LifecycleMachine: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        /// No book open, session inactive.
        case idle
        /// A book is open and nothing has played since it was opened or stopped: the
        /// session is not active and nothing is decoded.
        case stopped
        case playing
        /// Paused, within the grace window: background task held, decoded audio kept.
        case pausedReady(since: TimeInterval)
        /// Paused past the grace window: everything needed to resume is on disk.
        case pausedCold(since: TimeInterval)
        /// Interrupted by the system while playing; `userPaused`: a pause command came
        /// during the interruption, so its end does not resume.
        case interrupted(userPaused: Bool)

        var isPausedReady: Bool {
            if case .pausedReady = self { return true }
            return false
        }

        /// Nothing runs: the system suspends the app soon after it is in the background.
        /// An interruption too: it begins no background task, so a call in the background
        /// suspends the app for its length.
        var isQuiet: Bool {
            switch self {
            case .idle, .stopped, .pausedCold, .interrupted: true
            case .playing, .pausedReady: false
            }
        }
    }

    enum Input: Sendable, Equatable {
        /// A book was opened (opening never plays).
        case open
        case play
        case pause
        case stop
        /// The app's Stop (decision 68): as `stop`, without saving the position, which Stop
        /// deletes instead. From an interruption it ends the interruption's claim.
        case stopListening
        case closeBook
        case system(SystemEvent)
        case graceWindowElapsed
        case backgroundTaskExpired
        /// The session or the renderer refused to start after `play` (or after an
        /// interruption's end).
        case playFailed
        /// The system interrupted while a resume or a play it refused was being retried
        /// (`ActivationRetry`): the listener still meant to listen, so this is an
        /// interruption of playback, and its end resumes by the usual rules. A play is
        /// retried from a stop too.
        case retryInterrupted
        /// Playback the system interrupted goes on together with the app that interrupted it
        /// (`Rejoin`).
        case rejoin
        /// The session or the renderer refused `rejoin`.
        case rejoinFailed
    }

    enum Effect: Sendable, Equatable {
        case activateSession
        case deactivateSession
        case startRenderer
        case pauseRenderer
        case stopRenderer
        case rebuildRenderer
        case savePosition
        case publishNowPlaying
        case clearNowPlaying
        case beginBackgroundTask
        case endBackgroundTask
        case armGraceWindow(seconds: TimeInterval)
        case cancelGraceWindow
        case releaseDecodedAudio
    }

    private(set) var phase: Phase = .idle
    /// Where `playFailed` goes back to.
    private var phaseBeforePlay: Phase?

    mutating func handle(_ input: Input, now: TimeInterval, keepReadySeconds: TimeInterval) -> [Effect] {
        switch input {
        case .open:
            if phase == .idle { phase = .stopped }
            return []
        case .play:
            return play()
        case .pause:
            return pause(now: now, keepReadySeconds: keepReadySeconds)
        case .stop:
            guard phase != .idle else { return [] }
            phase = .stopped
            return Self.endingEffects
        case .stopListening:
            guard phase != .idle else { return [] }
            phase = .stopped
            return Self.endingEffects.filter { $0 != .savePosition }
        case .closeBook:
            guard phase != .idle else { return [] }
            phase = .idle
            return Self.endingEffects
        case .system(let event):
            return handle(event, now: now, keepReadySeconds: keepReadySeconds)
        case .graceWindowElapsed:
            guard case .pausedReady(let since) = phase else { return [] }
            phase = .pausedCold(since: since)
            return [.releaseDecodedAudio, .endBackgroundTask]
        case .backgroundTaskExpired:
            // The task is ended first, at once; past the window there is nothing to keep.
            guard case .pausedReady(let since) = phase else { return [.endBackgroundTask] }
            phase = .pausedCold(since: since)
            return [.endBackgroundTask, .cancelGraceWindow, .releaseDecodedAudio]
        case .playFailed:
            guard phase == .playing else { return [] }
            let before = phaseBeforePlay
            phaseBeforePlay = nil
            switch before {
            case .interrupted:
                // A resume the system refused (in the car, `'!pla'` while CarPlay moves the
                // output): ready, as after a pause, so the decoded audio stays and the
                // process keeps running while the resume is retried.
                phase = .pausedReady(since: now)
                return [.publishNowPlaying, .beginBackgroundTask, .armGraceWindow(seconds: max(keepReadySeconds, 0))]
            case .none:
                phase = .pausedCold(since: now)
            case .some(let before):
                phase = before
            }
            return [.publishNowPlaying]
        case .retryInterrupted:
            switch phase {
            case .stopped, .pausedReady, .pausedCold:
                phase = .interrupted(userPaused: false)
                // As an interruption of playback: no task and no window while it lasts.
                return [.cancelGraceWindow, .endBackgroundTask, .publishNowPlaying]
            case .idle, .playing, .interrupted:
                return []
            }
        case .rejoin:
            guard phase == .interrupted(userPaused: false) else { return [] }
            phase = .playing
            return [.activateSession, .startRenderer, .publishNowPlaying]
        case .rejoinFailed:
            // The interruption goes on, and its end resumes by the usual rules.
            guard phase == .playing else { return [] }
            phase = .interrupted(userPaused: false)
            return []
        }
    }

    /// Stop and close (and Stop Listening, without `.savePosition`): the only effects that
    /// deactivate the session and clear Now Playing.
    private static let endingEffects: [Effect] = [
        .savePosition, .pauseRenderer, .stopRenderer, .cancelGraceWindow, .endBackgroundTask,
        .deactivateSession, .clearNowPlaying,
    ]

    private mutating func play() -> [Effect] {
        switch phase {
        case .idle, .playing:
            return []
        case .stopped, .pausedCold, .interrupted:
            phaseBeforePlay = phase
            phase = .playing
            return [.activateSession, .startRenderer, .publishNowPlaying]
        case .pausedReady:
            phaseBeforePlay = phase
            phase = .playing
            // The window and the task are let go only once the renderer runs: a failed
            // start returns to the same paused state, which still ends them.
            return [.activateSession, .startRenderer, .cancelGraceWindow, .endBackgroundTask, .publishNowPlaying]
        }
    }

    private mutating func pause(now: TimeInterval, keepReadySeconds: TimeInterval) -> [Effect] {
        switch phase {
        case .playing:
            phase = .pausedReady(since: now)
            return [
                .savePosition, .pauseRenderer, .publishNowPlaying, .beginBackgroundTask,
                .armGraceWindow(seconds: max(keepReadySeconds, 0)),
            ]
        case .interrupted:
            // "Siri pause": remembered, so the interruption's end does not resume.
            phase = .interrupted(userPaused: true)
            return [.publishNowPlaying]
        case .idle, .stopped, .pausedReady, .pausedCold:
            return []
        }
    }

    private mutating func handle(_ event: SystemEvent, now: TimeInterval, keepReadySeconds: TimeInterval) -> [Effect] {
        switch event {
        case .interruptionBegan:
            guard phase == .playing else { return [] }
            phase = .interrupted(userPaused: false)
            return [.savePosition, .pauseRenderer, .publishNowPlaying]
        case .interruptionEnded(let shouldResume):
            guard case .interrupted(let userPaused) = phase else { return [] }
            if shouldResume, !userPaused {
                phaseBeforePlay = phase
                phase = .playing
                return [.activateSession, .startRenderer, .publishNowPlaying]
            }
            phase = .pausedReady(since: now)
            return [.publishNowPlaying, .beginBackgroundTask, .armGraceWindow(seconds: max(keepReadySeconds, 0))]
        case .routeChanged(let change):
            guard change.reason == .oldDeviceUnavailable else { return [] }
            return pause(now: now, keepReadySeconds: keepReadySeconds)
        case .mediaServicesReset:
            switch phase {
            case .idle: return []
            case .playing: return [.rebuildRenderer, .activateSession]
            case .stopped, .pausedReady, .pausedCold, .interrupted: return [.rebuildRenderer]
            }
        case .otherAudioStopped, .enteredBackground, .enteredForeground, .protectedDataAvailable, .remoteCommand:
            return []
        }
    }
}
