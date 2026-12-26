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
            let route = await dependencies.session.route()
            record(
                .sessionInterrupted, code: deactivation.reason, route: route,
                source: deactivation.source, mixes: isMixing)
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
            if deactivation.reason != nil && deactivation.reason != 0 {
                await endRejoin()
            }
            if wasPlaying || retry != nil {
                mayResumeOnSpeaker = wasPlayingOnSpeaker && route.ports == [.speaker]
                interruptedSince = now
                clearWaiting()
                stayed.setAudible(false, now: now)
                await beginRejoin(after: deactivation.reason, wasPlaying: wasPlaying)
            }
            // A disconnect can arrive separately after the original interruption.
            // Treat it like unplugging headphones, even if iOS later recommends resuming.
            if deactivation.reason == 4 { await enterPausePath() }
        case .interruptionEnded(let recommended):
            let lasted = interruptedSince.map { now - $0 }
            let route = await dependencies.session.route()
            let unsafeOutput = preferences.playsWithOtherApps && lasted != nil
                && (route.ports.isEmpty || (route.ports.contains(.speaker) && !mayResumeOnSpeaker))
            let shouldResume = !unsafeOutput && (recommended || resumesAnyway(lasted: lasted, route: route))
            record(.sessionInterruptionEnded, code: recommended ? 1 : shouldResume ? 2 : 0, seconds: lasted, route: route)
            // A recommendation against an ordinary resume must never start exclusive
            // audio. Keep an existing video check alive only on the original safe path.
            if !recommended, !shouldResume, isInBackground, interruptedPlay == nil,
               let pending = rejoin, pending.isTimely(at: now), pending.allows(route),
               lifecycle.phase == .interrupted(userPaused: false) {
                rejoin?.endedWithoutResume = true
                return
            }
            interruptedSince = nil
            let play = interruptedPlay
            interruptedPlay = nil
            if recommended { claimAudioSoon(interruptionEnded: true) }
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
            let route = await dependencies.session.route()
            if lifecycle.phase == .playing { wasPlayingOnSpeaker = route.ports == [.speaker] }
            record(
                .routeChanged, code: change.code, route: route,
                previousRoute: change.previousRoute)
            if change.reason == .oldDeviceUnavailable {
                // Pauses, and lets a refused resume go.
                await enterPausePath()
            } else {
                retrySoonAfterRouteChange()
            }
        case .otherAudioStopped:
            record(.otherAudioStopHint, mixes: isMixing)
            claimAudioSoon()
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
            claimDeadline = nil
            record(.enteredBackground)
            if lifecycle.phase.isQuiet { mayHaveBeenSuspended = true }
            // In the background a wait ends in the pause path after 60 s of silence.
            if waitingSince != nil { await evaluateWaiting() }
        case .enteredForeground:
            isInBackground = false
            record(.enteredForeground)
            // Returning to the book is a user action. Only passive audio-stop hints
            // need the delay that protects gaps between tracks.
            await claimAudioIfAlone()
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
            // A play or a step whose chapter read gave way to a later command of the
            // listener's did not fail (`keepError`).
            keepError(error)
            if !gaveWayToListener(error) { record(.remoteCommandFailed, code: remote.diagnosticCode) }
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
        // Under other rules, or as another text, a book's chapters may come where they
        // did not (`booksHeldUp`).
        switch change {
        case .rulesChanged(let changed), .textChanged(let changed):
            if let changed { booksHeldUp.remove(changed) } else { booksHeldUp = [] }
        case .bookReplaced(let changed), .bookRemoved(let changed):
            booksHeldUp.remove(changed)
        }
        guard let bookID = book?.bookID else { return }
        switch change {
        case .rulesChanged(let changed):
            guard changed == nil || changed == bookID else { return }
            // Sentence indices stay; the TTS text may not: the chapters prepared under the
            // old rules are let go, so that nothing of them is ever said, and a sentence the
            // on-device voice had nothing to say for is asked again.
            //
            // What is shown of them stays (`BookSession.shownOnly`): the text and its
            // sentences are the same, so while what is queued plays on behind the read
            // below, and after a Pause or Stop that ends that read, the players' sentence
            // and times and the listening position written follow the playhead as before.
            // Release check: the playhead moved into the chapter no longer held, and the
            // players went blank (no sentence, 0:00, no length) and nothing was written.
            let anchor = storedPosition(at: playhead)
            book?.letGoForNewPronunciations()
            speech.rendered = [:]
            speech.nothingToSay = []
            // While the listener waits to hear something (`listenerWaitsForChapters`:
            // playing, or a command of theirs given), the chapters in use are read again at
            // once: the read holds the gate, what is queued plays out behind it and nothing
            // more is queued, so a rule that does not end is silence, and the players say
            // why. Otherwise (paused, stopped) nothing is read: nothing shown depends on
            // the pronunciations (the players go on showing the place, `ShownPlace`), a
            // chapter has no time limit, and a read nobody waits for would go on for as
            // long as a rule that does not end. The play, the seek or the queue that needs
            // a chapter next reads it, and so does playback that goes on by itself at the
            // end of an interruption (`resumeAfterInterruption`).
            if listenerWaitsForChapters {
                await readChaptersInUse()
            } else if let index = queue.firstIndex(where: { !$0.hasStarted && $0.chapterIndex != playhead.chapterIndex }) {
                // What is queued of a later chapter goes back to assembly, which reads the
                // chapter before it queues from it: no item then starts in a chapter that
                // is not held, with no sentence to show and no place to write.
                await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
            }
            // The playhead's chapter is not held again: its stored place is kept, so that
            // what is written meanwhile, and a change of the text that follows, still know
            // where the playhead is (`HeldTextAnchor`, decision 121). Its index stays right:
            // the sentences did not change.
            if book?.chapters[playhead.chapterIndex] == nil, textAnchor == nil, let anchor {
                heldTextAnchor = HeldTextAnchor(position: anchor, playhead: playhead, isPlaced: true)
            }
        case .textChanged(let changed):
            guard changed == nil || changed == bookID else { return }
            await shownTextChanged()
        case .bookReplaced(let replaced):
            guard replaced == bookID else { return }
            do {
                try await performOpen(bookID: bookID, at: .resume)
            } catch {
                // The new text can't be served: nothing of the old text plays on. Paused
                // with the reason, as when a chapter can't be read while playing.
                keepError(error)
                switch lifecycle.phase {
                case .playing, .interrupted: await enterPausePath()
                case .idle, .stopped, .pausedReady, .pausedCold: break
                }
                await dropQueue()
                book?.letGoOfEveryChapter()
                // A place in the text that was replaced is no place in the new one.
                heldTextAnchor = nil
                shownPlace = nil
            }
        case .bookRemoved(let removed):
            guard removed == bookID else { return }
            await performClose()
        }
    }

    /// The open book's text replacements changed (`BookTextChange.textChanged`, decision
    /// 121): its shown text is another, and its chapters may be split into other sentences,
    /// so a sentence index held from before may name another sentence now. The stored text
    /// did not change, and neither did anything in stored coordinates.
    ///
    /// The chapters in use are prepared again. When each one a sentence index is held in has
    /// the sentences it had, at the same places in the stored text, the indices still name
    /// them: nothing is interrupted, as after a change of pronunciations; what is queued
    /// plays out and what is assembled from here on says the new text. Otherwise the playhead
    /// is put on the sentence that holds the place it was at in the stored text (`reanchor`):
    /// the sentence starts over once and playback goes on; paused stays paused. No position
    /// is written for it: the listener changed a rule, not the place. The snapshot that
    /// follows carries the highlight in the new text.
    ///
    /// The place is the playhead's stored start, or the place an earlier change could not
    /// put it back on (`HeldTextAnchor`): a rule that deletes the text under the playhead
    /// moves the playhead to what is left, and taking the rule back brings it back, because
    /// the place it was at is kept and never the place it was moved to. Playback is paused
    /// for the change in one case only: the chapter has no sentence left (a rule that matches
    /// too much). Playing on would go to the next chapter, or end the book and clear its
    /// listening position, for a rule the listener is likely to take back at once.
    ///
    /// A chapter that cannot be prepared again leaves nothing of the old text to play on:
    /// paused with the reason, as when a re-imported book cannot be served. The playhead's
    /// place is kept for when the chapter can be read (`HeldTextAnchor.isPlaced`).
    private func shownTextChanged() async {
        guard book != nil else { return }
        let anchor = storedPosition(at: playhead)
        // Also the chapters let go at a change of pronunciations: their sentences are the
        // ones the indices held count in.
        let before = (self.book?.shownOnly ?? [:]).merging(self.book?.chapters ?? [:]) { _, held in held }
        let inUse = chaptersInUse
        self.book?.letGoOfEveryChapter()
        speech.rendered = [:]
        speech.nothingToSay = []
        // The chapters a sentence index is held in: the playhead's, those of what is queued,
        // and the one assembly goes on in, unless it stands at that chapter's start with
        // nothing queued from it (the next chapter, read ahead): a start is a start.
        var indexed = Set([playhead.chapterIndex] + queue.map(\.chapterIndex))
        if assembly.next.sentenceIndex > 0 { indexed.insert(assembly.next.chapterIndex) }
        var keepsItsSentences = true
        for index in inUse.sorted() {
            let chapter: PreparedChapter
            do {
                // Read while paused or stopped too, unlike after a change of pronunciations
                // (`receive`): what the players and the reader's highlight show is the text
                // that changed. The wait shows only while the listener waits to hear
                // something (`readChapter`).
                chapter = try await loadChapter(index)
            } catch {
                // A chapter only read ahead is asked for again when playback reaches it.
                guard indexed.contains(index) else { continue }
                keepError(error)
                let wasAudible: Bool
                switch lifecycle.phase {
                case .playing, .interrupted: wasAudible = true
                case .idle, .stopped, .pausedReady, .pausedCold: wasAudible = false
                }
                // The queue goes before the pause: the pause saves the listening position,
                // and what is queued counts in the old sentences, which the chapters read so
                // far are no longer split into. With nothing queued it saves the playhead's
                // place as it was (`storedPosition(at:)`).
                await dropQueue()
                self.book?.letGoOfEveryChapter()
                // The players go on showing the place (`ShownPlace`), but not the sentence's
                // ranges: they were places in the text shown before the change.
                shownPlace?.sentence = nil
                if let anchor {
                    resetPlayback(at: playhead)
                    heldTextAnchor = HeldTextAnchor(position: anchor, playhead: playhead, isPlaced: false)
                }
                if wasAudible { await enterPausePath() }
                return
            }
            guard indexed.contains(index) else { continue }
            // A chapter that was not held is not known to have kept its sentences.
            guard let old = before[index], old.sentences.count == chapter.sentences.count,
                  zip(old.sentences, chapter.sentences).allSatisfy({ $0.storedRange == $1.storedRange })
            else {
                keepsItsSentences = false
                continue
            }
        }
        guard !keepsItsSentences else {
            // Audio made over the old split of a chapter only read ahead was let go
            // (`BookSession.hold`), and the scheduler's audio of the new one may have come
            // while the old chapter was still held and been refused (`BookSession.accept`):
            // it sends a chapter once. Read now, or that chapter would stay without audio.
            if await readMissingAudio(of: inUse) {
                await fillQueue()
                await afterFill()
            }
            return
        }
        guard let chapter = self.book?.chapters[playhead.chapterIndex] else { return }
        let sentence: Int
        if let anchor {
            sentence = chapter.sentenceIndex(containingStored: anchor.position.utf16Offset) ?? 0
        } else {
            // The playhead's chapter was not held and no place was kept for it: the index is
            // all there is, and stays (not the chapter's start).
            sentence = min(playhead.sentenceIndex, max(chapter.sentences.count - 1, 0))
        }
        await reanchor(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: sentence), keeping: anchor)
    }

    /// Asks the scheduler for the audio of each of `chapters` that is held without any
    /// (`refreshAudio`). True when it had some of the split held.
    private func readMissingAudio(of chapters: Set<Int>) async -> Bool {
        var read = false
        for index in chapters.sorted() where book?.chapters[index] != nil && book?.audio[index] == nil {
            await refreshAudio(chapter: index)
            if book?.audio[index] != nil { read = true }
        }
        return read
    }

    /// Puts the playhead on `target`, the sentence that now holds the stored place `anchor`
    /// it was at, after the chapters were split anew (`shownTextChanged`): everything queued
    /// counts in the old sentences and is thrown away, and assembly starts at `target` (at
    /// the start of its unit), playing on if it was playing. As a seek does (`move`), but not
    /// a move of the listening position: nothing is written, a book with no listening
    /// position keeps having none, the book that ended stays ended, and a sleep timer's fade
    /// goes on. The wait for the sentence's audio, should its text be new, is a command's
    /// (decision 84: the listener's change), with the retune ladder as after a change of
    /// voice.
    ///
    /// Where the landing does not start at `anchor` (the text there is gone), the place is
    /// kept (`keepTextAnchor`, decision 121). A chapter left with no sentence pauses playback
    /// (`shownTextChanged` says why); the pause's save writes the place kept.
    private func reanchor(at target: SentencePosition, keeping anchor: StoredListeningPosition?) async {
        await dropQueue()
        clearWaiting()
        // The audio the scheduler holds of the chapter, when it is of the new split already
        // (`BookSession.accept`); else its next event brings it.
        await refreshAudio(chapter: target.chapterIndex)
        let landing = await landing(for: target, forward: false)
        resetPlayback(at: landing)
        keepTextAnchor(anchor, at: landing)
        // No seek for the scheduler's debouncer (`ListeningDemand.seekGeneration`): the
        // place is the same, as at a restart of the sentence for new voice settings.
        stayed.reset(now: now)
        lastRestart = nil
        if book?.chapters[landing.chapterIndex]?.sentences.isEmpty == true {
            switch lifecycle.phase {
            case .playing, .interrupted: await enterPausePath()
            case .idle, .stopped, .pausedReady, .pausedCold: break
            }
        }
        if lifecycle.phase == .playing {
            commandAwaitsFirstAudio = true
            if case .cloud = speedVoice { ramp = .retune(anchor: landing) }
        } else if let ramp, ramp.anchor.chapterIndex == landing.chapterIndex {
            // A ladder anchored at a sentence of the old split: the next play starts its own.
            self.ramp = nil
        }
        trimChapters()
        await fillQueue()
        await afterFill()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
    }
}
