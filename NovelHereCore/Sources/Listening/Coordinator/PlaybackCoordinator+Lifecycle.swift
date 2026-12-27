import AudioToolbox
import Foundation
import ListeningContracts

// PLAN 7 through `LifecycleMachine`: the machine decides, this carries its effects out on
// the session, the renderer, Now Playing and the background task, in its order.
extension PlaybackCoordinator {
    /// Feeds the machine and carries out its effects. A start that fails (session or
    /// renderer) after `play` or an interruption's end is fed back as `playFailed`, so the
    /// machine returns to paused (after an interruption: paused and ready), and reported.
    func perform(_ input: LifecycleMachine.Input, requestedPlay: PlayRequest? = nil) async throws(PlaybackError) {
        // Resolve the start before the lifecycle changes the paused phase to playing.
        let time = now
        let start: SessionStart = switch input {
        case .rejoin: .rejoin
        case .system(.interruptionEnded): .systemResume
        case .play where requestedPlay == nil && activationRetry?.purpose == .resume: .systemResume
        case .play where requestedPlay != nil: await requestedSessionStart(at: time, remote: requestedPlay?.remoteCode != nil)
        default: .automatic
        }
        let effects = lifecycle.handle(input, now: time, keepReadySeconds: preferences.keepReadySeconds)
        do throws(PlaybackError) {
            try await execute(effects, givingWayToPause: input == .play || input == .rejoin, start: start)
        } catch {
            switch input {
            case .play, .system(.interruptionEnded):
                let recovery = lifecycle.handle(.playFailed, now: now, keepReadySeconds: preferences.keepReadySeconds)
                try? await execute(recovery)
            case .rejoin:
                try? await execute(lifecycle.handle(.rejoinFailed, now: now, keepReadySeconds: preferences.keepReadySeconds))
            default:
                break
            }
            publishKeepAlive()
            throw error
        }
        if lifecycle.phase.isQuiet, isInBackground { mayHaveBeenSuspended = true }
        if lifecycle.phase != .playing { pendingClaim = nil }
        publishKeepAlive()
    }

    /// What keeps the process running for playback now (design-3 §5.2): published when it
    /// changes, so the download runner hears the pause-grace end (`.pauseGrace` to `.none`).
    func publishKeepAlive() {
        let keepAlive: PlaybackKeepAlive = switch lifecycle.phase {
        case .playing: .playing
        case .pausedReady: .pauseGrace
        case .idle, .stopped, .pausedCold, .interrupted: .none
        }
        guard keepAlive != publishedKeepAlive else { return }
        publishedKeepAlive = keepAlive
        keepAliveBroadcaster.yield(keepAlive)
    }

    /// The pause path (PLAN 7): a pause command, the route losing its output, the sleep
    /// timer, the end of the book, 60 s of silence while waiting for the cloud. A refused
    /// resume still being retried is let go: it stays paused.
    func enterPausePath() async {
        await cancelActivationRetry()
        try? await perform(.pause)
        clearWaiting()
        stayed.setAudible(false, now: now)
    }

    /// `givingWayToPause`: for a play, whose activation can take a while.
    private func execute(
        _ effects: [LifecycleMachine.Effect], givingWayToPause: Bool = false, start: SessionStart = .automatic
    ) async throws(PlaybackError) {
        for effect in effects {
            switch effect {
            case .activateSession:
                try await activateSession(start: start)
            case .deactivateSession:
                await deactivateSession()
            case .startRenderer:
                if givingWayToPause { try giveWayToPause() }
                do throws(PlaybackError) {
                    try await startRenderer()
                    if start == .exclusiveFirst { try await mixAfterRequestedStart() }
                } catch {
                    // A session that activated but never rendered should not be kept
                    // as a working mixed session for the next Control Center Play.
                    if isMixing { await deactivateSession() }
                    throw error
                }
            case .pauseRenderer:
                positionBeforeResume = nil
                await dependencies.renderer.pause()
                boundaryDeadline = nil
                armTimer()
            case .stopRenderer:
                await dropQueue()
            case .rebuildRenderer:
                await dependencies.renderer.rebuild()
            case .savePosition:
                await savePlaybackPosition()
            case .publishNowPlaying:
                await publishNowPlaying(force: true)
            case .clearNowPlaying:
                showsNowPlaying = false
                publishedNowPlaying = nil
                await dependencies.nowPlaying.clear()
            case .beginBackgroundTask:
                await beginBackgroundTask()
            case .endBackgroundTask:
                await endBackgroundTask()
            case .armGraceWindow(let seconds):
                keepReadyDeadline = now + seconds
                armTimer()
            case .cancelGraceWindow:
                keepReadyDeadline = nil
                armTimer()
            case .releaseDecodedAudio:
                await dropQueue()
                trimChapters()
                record(.graceWindowEnded)
            }
        }
    }

    func deactivateSession() async {
        let route = await dependencies.session.route()
        await dependencies.session.deactivate(diagnostics: dependencies.diagnostics)
        isMixing = false
        record(.sessionDeactivated, route: route)
    }

    /// PLAN 7: "the play handler activates the session, starts the engine and checks it is
    /// running before playing; on failure it stays paused and reports".
    func startRenderer() async throws(PlaybackError) {
        let renderer = dependencies.renderer
        do {
            positionBeforeResume = playingItem == nil ? nil : await renderer.position()
            try await renderer.prepare()
            try await renderer.play()
        } catch {
            let failure = Self.rendererError(error)
            record(.engineStartFailed, code: failure.code)
            throw .renderer(failure)
        }
        guard await renderer.isEngineRunning else {
            record(.engineStartFailed, code: Self.engineNotRunningCode)
            await renderer.pause()
            throw .renderer(.engineStartFailed(code: Self.engineNotRunningCode))
        }
    }

    /// The code of a start the renderer reported as done while its engine was not running:
    /// the one `Playback` uses for the same case.
    static let engineNotRunningCode = Int(kAudioUnitErr_CannotDoInCurrentContext)

    static func rendererError(_ error: any Error) -> RendererError {
        error as? RendererError ?? .engineStartFailed(code: (error as NSError).code)
    }

    /// The last write of a pause or stop: the sentence playing at this moment. A book with
    /// no listening position writes none (decision 68).
    private func savePlaybackPosition() async {
        if lifecycle.phase != .idle { _ = await readPosition() }
        guard book?.hasListeningPosition == true else { return }
        submitPosition(activating: false)
    }

    // MARK: - Background task

    func beginBackgroundTask() async {
        guard heldBackgroundTask == nil else { return }
        let task = await dependencies.backgroundTasks.begin(onExpiration: { [weak self] in
            Task { @MainActor in await self?.backgroundTaskExpired() }
        })
        guard let task else { return }
        heldBackgroundTask = task
        record(.backgroundTaskBegan)
    }

    func endBackgroundTask() async {
        guard let task = heldBackgroundTask else { return }
        heldBackgroundTask = nil
        await dependencies.backgroundTasks.end(task)
        record(.backgroundTaskEnded)
    }

    /// The system is about to end the app: the task is ended at once, without waiting for
    /// the gate, then the machine goes cold.
    func backgroundTaskExpired() async {
        record(.backgroundTaskExpired)
        await endBackgroundTask()
        await gate.run {
            try? await self.perform(.backgroundTaskExpired)
            await self.refreshOutputs()
        }
    }
}

extension RendererError {
    var code: Int {
        switch self {
        case .graphUnavailable(let code), .engineStartFailed(let code): code
        }
    }
}
