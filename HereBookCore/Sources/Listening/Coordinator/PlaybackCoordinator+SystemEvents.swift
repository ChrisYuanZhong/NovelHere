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
        case .interruptionBegan:
            record(.sessionInterrupted)
            let wasPlaying = lifecycle.phase == .playing
            try? await perform(.system(event))
            if wasPlaying {
                clearWaiting()
                stayed.setAudible(false, now: now)
            }
        case .interruptionEnded(let shouldResume):
            record(.sessionInterruptionEnded, code: shouldResume ? 1 : 0)
            let resumes = shouldResume && lifecycle.phase == .interrupted(userPaused: false)
            do throws(PlaybackError) {
                try await perform(.system(event))
                if resumes {
                    // What was queued with settings changed during the interruption
                    // (design-2 §1.6, by fingerprint) is dropped: the sentence starts again.
                    if await dropQueueIfStale(), ramp?.isRetune != true { ramp = .retune(anchor: playhead) }
                    await resumeAudio()
                }
            } catch {
                lastError = error
            }
        case .routeChanged(let reason):
            record(.routeChanged, code: reason == .oldDeviceUnavailable ? 1 : 0)
            if reason == .oldDeviceUnavailable { await enterPausePath() }
        case .mediaServicesReset:
            record(.mediaServicesReset)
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
            // A voice may have been installed in Settings meanwhile.
            refreshExpectedVoice()
            // A wait goes on by the foreground's rule, or with the voice now there.
            if waitingSince != nil { await evaluateWaiting() }
            await dependencies.scheduler.trigger(.enteredForeground)
        case .protectedDataAvailable:
            await dependencies.scheduler.trigger(.protectedDataAvailable)
        }
    }

    /// Every command is logged, and so is one that fails: a diagnostics export tells which
    /// commands a car or a headset sends and whether they were carried out.
    private func performRemote(_ remote: RemoteCommand) async {
        record(.remoteCommand, code: remote.diagnosticCode, seconds: remote.skipSeconds)
        do throws(PlaybackError) {
            switch remote {
            case .play: _ = try await performPlay()
            case .pause: await performPause()
            case .togglePlayPause: try await performToggle()
            case .stop: await performStop()
            case .nextTrack: try await performTrack(forward: true)
            case .previousTrack: try await performTrack(forward: false)
            case .skipForward(let seconds):
                try await performSeek(SeekRequest(amount: Self.wholeSeconds(seconds), unit: .second, direction: .forward))
            case .skipBackward(let seconds):
                try await performSeek(SeekRequest(amount: Self.wholeSeconds(seconds), unit: .second, direction: .backward))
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
    func noteActivity() async {
        guard mayHaveBeenSuspended else { return }
        mayHaveBeenSuspended = false
        record(.resumedFromSuspension)
        await dependencies.scheduler.trigger(.resumedFromSuspension)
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
            try? await performOpen(bookID: bookID, at: .resume)
        case .bookRemoved(let removed):
            guard removed == bookID else { return }
            await performClose()
        }
    }
}
