import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// What the app feeds in from the system (PLAN 7), and what the library says changed in a
// book's text.
extension PlaybackCoordinator {
    func performHandle(_ event: SystemEvent) async {
        switch event {
        case .remoteCommand(let remote):
            await performRemote(remote)
        case .interruptionBegan(let deactivation):
            record(
                .sessionInterrupted, code: deactivation.reason, route: await dependencies.session.route(),
                source: deactivation.source)
            let wasPlaying = lifecycle.phase == .playing
            // A refused resume or play still being retried: the listener meant to listen, so
            // this interrupts playback and its end resumes by the usual rules. A play waiting
            // for the retries returns as committed; it is reported failed only if playback
            // does not start when the interruption ends.
            let retry = activationRetry
            if let retry {
                await cancelActivationRetry()
                interruptedPlay = retry.play.map { InterruptedPlay(request: $0, error: retry.error) }
            }
            try? await perform(retry != nil ? .retryInterrupted : .system(event))
            if wasPlaying || retry != nil {
                interruptedSince = now
                clearWaiting()
                stayed.setAudible(false, now: now)
            }
        case .interruptionEnded(let recommended):
            let lasted = interruptedSince.map { now - $0 }
            interruptedSince = nil
            let play = interruptedPlay
            interruptedPlay = nil
            let route = await dependencies.session.route()
            let shouldResume = recommended || resumesAnyway(lasted: lasted, route: route)
            record(.sessionInterruptionEnded, code: recommended ? 1 : shouldResume ? 2 : 0, seconds: lasted, route: route)
            let resumes = shouldResume && lifecycle.phase == .interrupted(userPaused: false)
            do throws(PlaybackError) {
                try await perform(.system(.interruptionEnded(shouldResume: shouldResume)))
                if resumes {
                    await resumeAfterInterruption(forPlay: play != nil)
                    if play != nil { await carryOutRefusedPlay() }
                } else if let play {
                    // The play the system refused before the interruption does not start.
                    reportFailedPlay(play.request, error: play.error)
                }
            } catch {
                // `'!pla'` while the output moves (CarPlay): paused and ready, tried again
                // shortly (for the play that asked, if one did); anything else is reported at
                // once.
                var retrying = false
                if resumes { retrying = await beginActivationRetry(.resume, for: play?.request, after: error) }
                if !retrying {
                    lastError = error
                    if let play { reportFailedPlay(play.request, error: error) }
                }
            }
        case .routeChanged(let change):
            record(
                .routeChanged, code: change.code, route: await dependencies.session.route(),
                previousRoute: change.previousRoute)
            if change.reason == .oldDeviceUnavailable {
                // Pauses, and lets a refused resume go.
                await enterPausePath()
            } else {
                retrySoonAfterRouteChange()
            }
        case .mediaServicesReset:
            record(.mediaServicesReset, route: await dependencies.session.route())
            do throws(PlaybackError) {
                try await perform(.system(event))
            } catch {
                // The session would not come back: paused, reported, never trapped.
                lastError = error
                await enterPausePath()
            }
        case .enteredBackground:
            isInBackground = true
            record(.enteredBackground)
            if lifecycle.phase.isQuiet { mayHaveBeenSuspended = true }
            // In the background a wait ends in the pause path after 60 s of silence.
            if waitingSince != nil { await evaluateWaiting() }
        case .enteredForeground:
            isInBackground = false
            record(.enteredForeground)
            speech.isUnavailable = false
            // A voice may have been installed in Settings meanwhile, and one that failed
            // is tried again.
            speech.excludedVoices = []
            refreshExpectedVoice()
            // A wait goes on by the foreground's rule, or with the voice now there.
            if waitingSince != nil { await evaluateWaiting() }
            await dependencies.scheduler.trigger(.enteredForeground)
        case .protectedDataAvailable:
            await dependencies.scheduler.trigger(.protectedDataAvailable)
        }
    }

    /// Resume After Short Interruptions (requests-8 decision 60): an interruption that
    /// began while playing, lasted at most `briefInterruptionSeconds` and ended without the
    /// system's recommendation resumes anyway when the setting is on, as other audiobook
    /// players do after the car door opens; never when the audio would play from the phone
    /// itself (the output in use went away).
    private func resumesAnyway(lasted: TimeInterval?, route: AudioRoute) -> Bool {
        guard preferences.resumesAfterBriefInterruptions, let lasted else { return false }
        return lasted <= Self.briefInterruptionSeconds && !route.isPhoneSpeaker
    }

    /// The longest interruption Resume After Short Interruptions resumes after.
    static let briefInterruptionSeconds: TimeInterval = 3

    /// Every command is logged with the route, and so is one that fails: a diagnostics
    /// export tells which commands a car or a headset sends, where the audio went and
    /// whether they were carried out. A play the system refuses with `'!pla'` is reported as
    /// failed only once its retries give up (`ActivationRetry`). Every remote command lets
    /// go a refused resume or play still being retried, except one that plays, which
    /// decides in `performPlay` (a resume's retries go on for it if it is refused too).
    ///
    /// While the open book's listening is not the active listening progress (stopped in the
    /// app, ended, never listened to, or only opened to read: decisions 68, 91), a play or a
    /// move is ignored and recorded (`RemoteGate`): a car's play on connecting, or a tap on
    /// AirPods, never restarts a book the listener stopped or only read.
    private func performRemote(_ remote: RemoteCommand) async {
        record(.remoteCommand, code: remote.diagnosticCode, route: await dependencies.session.route())
        let isPlaceholder = book != nil && !isOpenBookActive
        guard RemoteGate.accepts(remote, isPlaceholder: isPlaceholder) else {
            record(.remoteCommandIgnored, code: remote.diagnosticCode)
            return
        }
        switch remote {
        case .play, .togglePlayPause: break
        default: await cancelActivationRetry()
        }
        do throws(PlaybackError) {
            switch remote {
            case .play: _ = try await performPlay(remote: remote)
            case .pause: await performPause()
            case .togglePlayPause: try await performToggle(remote: remote)
            case .stop: await performStop()
            case .nextTrack, .seekForward(.ended): try await performTrack(forward: true)
            case .previousTrack, .seekBackward(.ended): try await performTrack(forward: false)
            // A fast-forward or rewind steps when it ends, so a hold is one step too.
            case .seekForward(.began), .seekBackward(.began): break
            // The current voice's speed (requests-6 decision 49), as Siri sets it.
            case .changePlaybackRate(let rate): await performSetRate(rate)
            }
            lastError = nil
        } catch {
            lastError = error
            record(.remoteCommandFailed, code: remote.diagnosticCode)
        }
    }

    /// The first event after the app went quiet in the background: it was suspended, and the
    /// scheduler re-creates its path monitor (`SchedulerTrigger.resumedFromSuspension`).
    ///
    /// The coordinator forgets the path it last heard of too, as the scheduler does: a
    /// "no network" from before the suspension (paused in a tunnel, on a flight) is stale.
    /// Its status after the new monitor reports (within `SchedulerTuning.pathReportWaitSeconds`,
    /// about 0.6 s) arrives behind the command this event belongs to, so a Play from the lock
    /// screen waits for it instead of handing the stale report's sentence to the on-device
    /// voice. With truly no path that status ends the wait in the on-device voice, as a
    /// failed check does. `lastCloudCanPlay` is left as it was, so that status is compared
    /// with what playback last chose by.
    ///
    /// Before that, every command and event first ends a minutes sleep timer whose deadline
    /// has passed (`fireSleepTimerIfDue`): suspended, its timer task wakes only with them.
    func noteActivity() async {
        await fireSleepTimerIfDue()
        guard mayHaveBeenSuspended else { return }
        mayHaveBeenSuspended = false
        record(.resumedFromSuspension)
        await dependencies.scheduler.trigger(.resumedFromSuspension)
        link.forgetPath()
    }

    // MARK: - Book text changes

    /// One change of `BookTextSource.changes()`, through the gate.
    func handleTextChange(_ change: BookTextChange) async {
        await gate.run {
            await self.receive(change)
            await self.refreshOutputs()
        }
    }

    private func receive(_ change: BookTextChange) async {
        // A book gone, open or not, takes its active listening progress (decision 91).
        if case .bookRemoved(let removed) = change { endActiveProgress(of: removed) }
        guard let bookID = book?.bookID else { return }
        switch change {
        case .rulesChanged(let changed):
            guard changed == nil || changed == bookID else { return }
            // Sentence indices stay; the TTS text may not: the chapters in use are prepared
            // again, and a sentence the on-device voice had nothing to say for is asked again.
            let inUse = Set([playhead.chapterIndex, assembly.next.chapterIndex] + queue.map(\.chapterIndex))
            book?.chapters = [:]
            speech.rendered = [:]
            speech.nothingToSay = []
            for chapter in inUse.sorted() { _ = await preparedChapter(chapter) }
        case .bookReplaced(let replaced):
            guard replaced == bookID else { return }
            do {
                try await performOpen(bookID: bookID, at: .resume)
            } catch {
                // The new text can't be served: nothing of the old text plays on. Paused
                // with the reason, as when a chapter can't be read while playing.
                lastError = error
                switch lifecycle.phase {
                case .playing, .interrupted: await enterPausePath()
                case .idle, .stopped, .pausedReady, .pausedCold: break
                }
                await dropQueue()
                book?.chapters = [:]
            }
        case .bookRemoved(let removed):
            guard removed == bookID else { return }
            await performClose()
        }
    }
}
