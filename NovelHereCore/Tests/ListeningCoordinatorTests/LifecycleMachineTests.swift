import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// PLAN 7's lifecycle table and rules, row by row, on the machine alone (PLAN 12: "the
/// pause/resume state machine unit-tested with injected events").
@Suite struct LifecycleMachineTests {
    typealias Effect = LifecycleMachine.Effect

    /// A machine that is playing.
    static func playing() -> LifecycleMachine {
        var machine = LifecycleMachine()
        _ = machine.handle(.open, now: 0, keepReadySeconds: 20)
        _ = machine.handle(.play, now: 0, keepReadySeconds: 20)
        return machine
    }

    @Test func openingNeverPlays() {
        var machine = LifecycleMachine()
        #expect(machine.handle(.open, now: 0, keepReadySeconds: 20).isEmpty)
        #expect(machine.phase == .stopped)
    }

    @Test func playActivatesTheSessionThenStartsTheRenderer() {
        var machine = LifecycleMachine()
        _ = machine.handle(.open, now: 0, keepReadySeconds: 20)
        #expect(machine.handle(.play, now: 0, keepReadySeconds: 20) == [.activateSession, .startRenderer, .publishNowPlaying])
        #expect(machine.phase == .playing)
        #expect(machine.handle(.play, now: 1, keepReadySeconds: 20).isEmpty)
    }

    @Test func pauseKeepsTheSessionAndNowPlayingAndBeginsOneBackgroundTask() {
        var machine = Self.playing()
        let effects = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        #expect(effects == [.savePosition, .pauseRenderer, .publishNowPlaying, .beginBackgroundTask, .armGraceWindow(seconds: 20)])
        #expect(!effects.contains(.deactivateSession))
        #expect(!effects.contains(.clearNowPlaying))
        #expect(!effects.contains(.stopRenderer))
        #expect(machine.phase == .pausedReady(since: 5))
        #expect(machine.handle(.pause, now: 6, keepReadySeconds: 20).isEmpty)
    }

    /// Decision 68: the app's Stop ends as a stop does, without saving the position, which
    /// it deletes instead; from an interruption it ends the interruption's claim.
    @Test func stopListeningEndsLikeAStopWithoutSaving() {
        let ending: [Effect] = [
            .pauseRenderer, .stopRenderer, .cancelGraceWindow, .endBackgroundTask, .deactivateSession, .clearNowPlaying,
        ]
        var playing = Self.playing()
        #expect(playing.handle(.stopListening, now: 1, keepReadySeconds: 20) == ending)
        #expect(playing.phase == .stopped)

        var paused = Self.playing()
        _ = paused.handle(.pause, now: 1, keepReadySeconds: 20)
        #expect(paused.handle(.stopListening, now: 2, keepReadySeconds: 20) == ending)
        #expect(paused.phase == .stopped)

        var interrupted = Self.playing()
        _ = interrupted.handle(.system(.interruptionBegan()), now: 1, keepReadySeconds: 20)
        #expect(interrupted.handle(.stopListening, now: 2, keepReadySeconds: 20) == ending)
        #expect(interrupted.phase == .stopped)
        // Its end resumes nothing.
        #expect(interrupted.handle(.system(.interruptionEnded(shouldResume: true)), now: 3, keepReadySeconds: 20).isEmpty)

        var stopped = LifecycleMachine()
        _ = stopped.handle(.open, now: 0, keepReadySeconds: 20)
        #expect(stopped.handle(.stopListening, now: 1, keepReadySeconds: 20) == ending)
        #expect(stopped.phase == .stopped)

        var idle = LifecycleMachine()
        #expect(idle.handle(.stopListening, now: 0, keepReadySeconds: 20).isEmpty)
        #expect(idle.phase == .idle)
    }

    @Test func theGraceWindowReleasesDecodedAudioAndEndsTheTask() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        #expect(machine.handle(.graceWindowElapsed, now: 25, keepReadySeconds: 20) == [.releaseDecodedAudio, .endBackgroundTask])
        #expect(machine.phase == .pausedCold)
        #expect(machine.handle(.graceWindowElapsed, now: 30, keepReadySeconds: 20).isEmpty)
    }

    @Test func resumingWithinTheWindowEndsTheTaskOnlyOnceTheRendererRuns() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        #expect(machine.handle(.play, now: 8, keepReadySeconds: 20) == [
            .activateSession, .startRenderer, .cancelGraceWindow, .endBackgroundTask, .publishNowPlaying,
        ])
    }

    @Test func resumingWhenColdStartsEverythingAgain() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        _ = machine.handle(.graceWindowElapsed, now: 25, keepReadySeconds: 20)
        #expect(machine.handle(.play, now: 3_600, keepReadySeconds: 20) == [.activateSession, .startRenderer, .publishNowPlaying])
        #expect(machine.phase == .playing)
    }

    @Test func aFailedStartGoesBackToWhereItWas() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        _ = machine.handle(.play, now: 8, keepReadySeconds: 20)
        #expect(machine.handle(.playFailed, now: 8, keepReadySeconds: 20) == [.publishNowPlaying])
        // Still within the window, whose timer and task were not let go: they end it.
        #expect(machine.phase == .pausedReady(since: 5))
        #expect(machine.handle(.graceWindowElapsed, now: 25, keepReadySeconds: 20) == [.releaseDecodedAudio, .endBackgroundTask])
    }

    /// A resume the system refused (`'!pla'` in the car): paused and ready, as after a pause,
    /// so the decoded audio stays and a background task keeps the process for the retries.
    @Test func aFailedResumeAfterAnInterruptionStaysReady() {
        var machine = Self.playing()
        _ = machine.handle(.system(.interruptionBegan()), now: 5, keepReadySeconds: 20)
        _ = machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 6, keepReadySeconds: 20)
        #expect(machine.handle(.playFailed, now: 6.2, keepReadySeconds: 20) == [
            .publishNowPlaying, .beginBackgroundTask, .armGraceWindow(seconds: 20),
        ])
        #expect(machine.phase == .pausedReady(since: 6.2))

        // A retry that fails too returns to the same state, whose window and task stay.
        #expect(machine.handle(.play, now: 7, keepReadySeconds: 20) == [
            .activateSession, .startRenderer, .cancelGraceWindow, .endBackgroundTask, .publishNowPlaying,
        ])
        #expect(machine.handle(.playFailed, now: 7, keepReadySeconds: 20) == [.publishNowPlaying])
        #expect(machine.phase == .pausedReady(since: 6.2))
        #expect(machine.handle(.graceWindowElapsed, now: 26.2, keepReadySeconds: 20) == [
            .releaseDecodedAudio, .endBackgroundTask,
        ])
        #expect(machine.phase == .pausedCold)
    }

    /// The system interrupts again while a refused resume is retried: an interruption of
    /// playback (no task, no window), whose end resumes by the usual rules.
    @Test func anInterruptionDuringTheRetriesIsAnInterruptionOfPlayback() {
        var machine = Self.playing()
        _ = machine.handle(.system(.interruptionBegan()), now: 5, keepReadySeconds: 20)
        _ = machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 6, keepReadySeconds: 20)
        _ = machine.handle(.playFailed, now: 6, keepReadySeconds: 20)
        #expect(machine.handle(.retryInterrupted, now: 7, keepReadySeconds: 20) == [
            .cancelGraceWindow, .endBackgroundTask, .publishNowPlaying,
        ])
        #expect(machine.phase == .interrupted(userPaused: false))
        #expect(machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 8, keepReadySeconds: 20) == [
            .activateSession, .startRenderer, .publishNowPlaying,
        ])
        #expect(machine.phase == .playing)

        // Nothing to interrupt when playing or with no book.
        #expect(machine.handle(.retryInterrupted, now: 9, keepReadySeconds: 20).isEmpty)
        var idle = LifecycleMachine()
        #expect(idle.handle(.retryInterrupted, now: 1, keepReadySeconds: 20).isEmpty)
        #expect(idle.phase == .idle)
    }

    /// A play refused after a stop is retried from the stop: an interruption during its
    /// retries is an interruption of playback too.
    @Test func anInterruptionDuringTheRetriesOfAPlayFromAStopIsAnInterruptionOfPlayback() {
        var machine = LifecycleMachine()
        _ = machine.handle(.open, now: 0, keepReadySeconds: 20)
        _ = machine.handle(.play, now: 1, keepReadySeconds: 20)
        #expect(machine.handle(.playFailed, now: 1, keepReadySeconds: 20) == [.publishNowPlaying])
        #expect(machine.phase == .stopped)
        #expect(machine.handle(.retryInterrupted, now: 2, keepReadySeconds: 20) == [
            .cancelGraceWindow, .endBackgroundTask, .publishNowPlaying,
        ])
        #expect(machine.phase == .interrupted(userPaused: false))
        #expect(machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 3, keepReadySeconds: 20) == [
            .activateSession, .startRenderer, .publishNowPlaying,
        ])
        #expect(machine.phase == .playing)
    }

    @Test func stopAndCloseAloneDeactivateTheSessionAndClearNowPlaying() {
        var machine = Self.playing()
        let stop = machine.handle(.stop, now: 5, keepReadySeconds: 20)
        #expect(stop.contains(.deactivateSession))
        #expect(stop.contains(.clearNowPlaying))
        #expect(stop.contains(.endBackgroundTask))
        #expect(stop.first == .savePosition)
        #expect(machine.phase == .stopped)
        _ = machine.handle(.play, now: 6, keepReadySeconds: 20)
        let close = machine.handle(.closeBook, now: 7, keepReadySeconds: 20)
        #expect(close.contains(.deactivateSession))
        #expect(close.contains(.clearNowPlaying))
        #expect(machine.phase == .idle)

        // No other input does.
        let inputs: [LifecycleMachine.Input] = [
            .open, .play, .pause, .graceWindowElapsed, .backgroundTaskExpired, .playFailed, .retryInterrupted,
            .system(.interruptionBegan()), .system(.interruptionEnded(shouldResume: true)),
            .system(.interruptionEnded(shouldResume: false)), .system(.routeChanged(.oldDeviceUnavailable)),
            .system(.routeChanged(.other)), .system(.mediaServicesReset), .system(.enteredBackground),
            .system(.enteredForeground), .system(.protectedDataAvailable), .system(.remoteCommand(.pause)),
        ]
        var other = LifecycleMachine()
        for (step, input) in (inputs + inputs + inputs).enumerated() {
            let effects = other.handle(input, now: Double(step), keepReadySeconds: 20)
            #expect(!effects.contains(.deactivateSession))
            #expect(!effects.contains(.clearNowPlaying))
        }
    }

    @Test func anInterruptionWithShouldResumeResumesWhatWasPlaying() {
        var machine = Self.playing()
        #expect(machine.handle(.system(.interruptionBegan()), now: 5, keepReadySeconds: 20) == [
            .savePosition, .pauseRenderer, .publishNowPlaying,
        ])
        #expect(machine.phase == .interrupted(userPaused: false))
        #expect(machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 60, keepReadySeconds: 20) == [
            .activateSession, .startRenderer, .publishNowPlaying,
        ])
        #expect(machine.phase == .playing)
    }

    @Test func anInterruptionWithoutShouldResumeStaysPaused() {
        var machine = Self.playing()
        _ = machine.handle(.system(.interruptionBegan()), now: 5, keepReadySeconds: 20)
        let effects = machine.handle(.system(.interruptionEnded(shouldResume: false)), now: 60, keepReadySeconds: 20)
        #expect(!effects.contains(.startRenderer))
        #expect(effects.contains(.beginBackgroundTask))
        #expect(machine.phase == .pausedReady(since: 60))
    }

    @Test func aPauseDuringTheInterruptionWins() {
        // "Siri pause": the system interrupts, the listener says pause, the system then
        // recommends resuming.
        var machine = Self.playing()
        _ = machine.handle(.system(.interruptionBegan()), now: 5, keepReadySeconds: 20)
        #expect(machine.handle(.pause, now: 6, keepReadySeconds: 20) == [.publishNowPlaying])
        #expect(machine.phase == .interrupted(userPaused: true))
        let effects = machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 7, keepReadySeconds: 20)
        #expect(!effects.contains(.startRenderer))
        #expect(machine.phase == .pausedReady(since: 7))
    }

    @Test func anInterruptionWhilePausedNeverResumes() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        #expect(machine.handle(.system(.interruptionBegan()), now: 6, keepReadySeconds: 20).isEmpty)
        #expect(machine.handle(.system(.interruptionEnded(shouldResume: true)), now: 7, keepReadySeconds: 20).isEmpty)
        #expect(machine.phase == .pausedReady(since: 5))
    }

    @Test func losingTheOutputPausesAsTheListenerWould() {
        var machine = Self.playing()
        let effects = machine.handle(.system(.routeChanged(.oldDeviceUnavailable)), now: 5, keepReadySeconds: 20)
        #expect(effects.contains(.pauseRenderer))
        #expect(!effects.contains(.deactivateSession))
        #expect(machine.phase == .pausedReady(since: 5))
        var other = Self.playing()
        #expect(other.handle(.system(.routeChanged(.other)), now: 5, keepReadySeconds: 20).isEmpty)
        // As the system reports it: the raw reason (2: the old device is unavailable) and the
        // outputs before; any other reason (1: a new device) does nothing.
        let previous = AudioRoute(ports: [.bluetoothA2DP])
        #expect(other.handle(.system(.routeChanged(RouteChange(code: 1, previousRoute: previous))), now: 6, keepReadySeconds: 20).isEmpty)
        #expect(other.handle(.system(.routeChanged(RouteChange(code: 2, previousRoute: previous))), now: 7, keepReadySeconds: 20)
            .contains(.pauseRenderer))
        #expect(other.phase == .pausedReady(since: 7))
    }

    @Test func aMediaServicesResetRebuildsAndActivatesOnlyWhilePlaying() {
        var machine = Self.playing()
        #expect(machine.handle(.system(.mediaServicesReset), now: 5, keepReadySeconds: 20) == [.rebuildRenderer, .activateSession])
        _ = machine.handle(.pause, now: 6, keepReadySeconds: 20)
        #expect(machine.handle(.system(.mediaServicesReset), now: 7, keepReadySeconds: 20) == [.rebuildRenderer])
        #expect(machine.phase == .pausedReady(since: 6))
    }

    @Test func anExpiredTaskIsEndedFirst() {
        var machine = Self.playing()
        _ = machine.handle(.pause, now: 5, keepReadySeconds: 20)
        let effects = machine.handle(.backgroundTaskExpired, now: 15, keepReadySeconds: 20)
        #expect(effects.first == .endBackgroundTask)
        #expect(effects.contains(.releaseDecodedAudio))
        #expect(machine.phase == .pausedCold)
    }

    @Test func everyBackgroundTaskBegunIsEnded() {
        // Every sequence of inputs, run to a quiet end, leaves no task held.
        let inputs: [LifecycleMachine.Input] = [
            .play, .pause, .stop, .system(.interruptionBegan()), .system(.interruptionEnded(shouldResume: true)),
            .system(.interruptionEnded(shouldResume: false)), .system(.routeChanged(.oldDeviceUnavailable)),
            .graceWindowElapsed, .backgroundTaskExpired, .playFailed, .system(.mediaServicesReset), .retryInterrupted,
        ]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var machine = LifecycleMachine()
            var held = 0
            var window = false
            func run(_ input: LifecycleMachine.Input, _ now: Double) {
                for effect in machine.handle(input, now: now, keepReadySeconds: 20) {
                    switch effect {
                    case .beginBackgroundTask:
                        #expect(held == 0)
                        held = 1
                    case .endBackgroundTask: held = 0
                    case .armGraceWindow: window = true
                    case .cancelGraceWindow: window = false
                    default: break
                    }
                }
            }
            run(.open, 0)
            for step in 1...12 { run(inputs.randomElement(using: &generator)!, Double(step)) }
            // What the coordinator does with time: the window ends and so does the task.
            if window { run(.graceWindowElapsed, 100) }
            if held == 1 { run(.pause, 101); if window { run(.graceWindowElapsed, 200) } }
            #expect(held == 0)
        }
    }
}
