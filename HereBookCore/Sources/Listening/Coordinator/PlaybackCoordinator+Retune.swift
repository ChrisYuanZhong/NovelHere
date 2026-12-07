import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Speed and voice changes (requests-6 decisions 49, 50, 52; design-2 §2.2). A speed commit
// for the voice playing, a switch to another voice and an audio-affecting edit of the voice
// playing all restart the current sentence: playback stops at once and starts again at the
// beginning of the sentence with the new settings, with the ladder 20 characters × the
// speed, then the voice's first request size after 3 s heard, then the grow-with-time ramp
// (decision 85). Audio already stored with the new
// settings plays instead of being bought; nothing is deleted. Paused, the next play starts
// the paused sentence again when what is queued was made with other settings (by
// fingerprint, so a switch to a config with the same voice and speed resumes where it
// paused). The lazy cut of design-2 §1.4 is gone.
extension PlaybackCoordinator {
    /// How long a voice switch waits for the scheduler to name another voice before it is
    /// taken as a switch to the same voice (another config with the same fingerprint).
    static let voiceChangeWaitSeconds: TimeInterval = 2

    // MARK: - Commands

    /// Sets `voice`'s speed (nil: the current voice), on the grid within that voice's range
    /// (`VoiceSpeeds.range(of:)`). True when it changed.
    @discardableResult
    func performSetRate(_ rate: Double, for voice: SpeedVoice? = nil) async -> Bool {
        let target = voice ?? speedVoice
        let speeds = preferences.speeds.setting(rate, for: target)
        let new = speeds.speed(of: target)
        let old = preferences.speeds.speed(of: target)
        guard new != old else {
            await sendDemand(force: true)
            return false
        }
        let audible = target == speedVoice && playsCurrentVoice
            && speedSupport.speaks(at: old) != speedSupport.speaks(at: new)
        preferences.speeds = speeds
        if await !speedsChanged([target], audible: audible) { await sendDemand(force: true) }
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
        return true
    }

    /// The speeds of `voices` in `preferences` just changed (a command or new settings):
    /// when the voice playing speaks at another speed now (`audible`; not for a Fixed Speed
    /// voice, nor past what the on-device voice can make), it restarts its sentence;
    /// another voice's change reaches the scheduler with the demand. True when the restart
    /// ran, which sent the demand with the new speeds.
    func speedsChanged(_ voices: [SpeedVoice], audible: Bool) async -> Bool {
        for voice in voices {
            record(.rateChanged, value: preferences.speeds.speed(of: voice))
            if voice == .onDevice { speech.resetPace(to: localRate) }
        }
        let restarted = audible ? await restartAtCurrentSentence(reason: .retune) : false
        await publishNowPlaying(force: true)
        return restarted
    }

    /// True when the edited voice is the voice playing (or, paused, the current voice), so
    /// the change is heard.
    func performRetune(_ reason: RetuneReason) async -> Bool {
        var affectsCurrent = false
        switch reason {
        case .voiceEdit(let configID, let revision, let previous):
            configRevision = revision
            if let previous {
                let playing = playingItem?.cloudRun?.layout.fingerprint
                let current = book?.audio[playhead.chapterIndex]?.currentFingerprint
                affectsCurrent = [playing, link.activeVoice, current].contains(previous)
            } else {
                let playing = playingItem?.cloudRun?.layout.configID
                affectsCurrent = (playing ?? link.activeConfigID) == configID
            }
        }
        // The restart sends the demand with the new revision itself.
        if affectsCurrent, await restartAtCurrentSentence(reason: .retune) { return true }
        await sendDemand(force: true)
        return affectsCurrent
    }

    // MARK: - The restart

    /// Restarts the current sentence with the settings in force now (requests-6 §3.3).
    ///
    /// Playing: the playhead is read (the unit playing, by its first sentence), the queue
    /// dropped (the renderer stops at once), and assembly starts again at the playhead (in a
    /// piece still arriving, at its `cutPoint`, which the playhead moves back to); for a
    /// cloud voice with the retune ramp anchored there (the on-device voice needs no
    /// ladder, and a hand-off to it goes on: nothing is asked of the cloud for its sake).
    /// The scheduler hears the new settings first (unless it has them already), so it asks
    /// with them, and the chapter's audio is read fresh, so audio already stored with them
    /// plays at once. Paused: nothing now; the next play compares what is queued with the
    /// current voice (`queueHoldsStaleAudio`). Stopped, or no book open: nothing. Called
    /// again for the same sentence and settings with nothing moved since, it restarts
    /// nothing.
    ///
    /// True when it ran (playing, a book open): the scheduler then has the demand with the
    /// settings in force, and the caller need not send it again.
    @discardableResult
    func restartAtCurrentSentence(reason: StartupDiagnostic.Kind) async -> Bool {
        guard book != nil, lifecycle.phase == .playing else { return false }
        _ = await readPosition()
        await sendDemand(force: false)
        await refreshAudio(chapter: playhead.chapterIndex)
        let resume = cutPoint
        let mark = RestartMark(
            playhead: resume, fingerprint: book?.audio[resume.chapterIndex]?.currentFingerprint,
            localRate: localRate, voicePreference: voicePreference)
        if mark == lastRestart, !queueHoldsStaleAudio { return true }
        openTrace(reason)
        await dropQueue()
        resetPlayback(at: resume)
        clearWaiting()
        // The listener's change (a speed, a voice, an edit of it): a wait for the new audio
        // is the command's (decision 84). A hand-off goes on, as said above.
        commandAwaitsFirstAudio = true
        hasEnded = false
        if case .cloud = speedVoice { ramp = .retune(anchor: playhead) }
        lastRestart = mark
        stayed.reset(now: now)
        // The trace closes when the new audio starts (`retuneCut` in `itemStarted`).
        traceStage(.retuneAnchored)
        await sendDemand(force: true)
        await fillQueue()
        await afterFill()
        await publishNowPlaying(force: true)
        return true
    }

    // MARK: - Voice switches (requests-6 decision 52)

    /// A `.link` arrived, after `previous` was the current voice: a switch the listener
    /// asked for is decided when the scheduler names another voice (the notice, and while
    /// playing the restart: the switch plays the new voice); a quota failover to another
    /// voice resets the stay ramp only. A switch to a config with the same fingerprint
    /// changes nothing heard: no notice, no restart, nothing bought again.
    func noteActiveVoice(previous: VoiceFingerprint?) async {
        if let pending = pendingVoiceChange {
            guard link.activeVoice != pending.fingerprint else { return }
            pendingVoiceChange = nil
            armTimer()
            stayed.reset(now: now)
            await refreshAudio(chapter: playhead.chapterIndex)
            noticeAfterChange(.voice, before: pending.before)
            await restartAtCurrentSentence(reason: .retune)
            return
        }
        if link.activeVoice != previous, previous != nil {
            stayed.reset(now: now)
        }
    }

    /// A voice switch the scheduler showed as the same voice until its deadline.
    func dropPendingVoiceChange() {
        pendingVoiceChange = nil
        armTimer()
    }

    // MARK: - Helpers

    /// What plays now (or is paused on) is the current voice, or nothing has started: not a
    /// fallback (a download or the Short-term Buffer at its own speed), which a speed
    /// change does not touch; the new speed is heard when the current voice takes over.
    var playsCurrentVoice: Bool {
        guard let item = playingItem, case .cloud(let run) = item.content else { return true }
        return !run.layout.isFallback
    }

    /// Paused by the user, an interruption or the sleep timer (not stopped, not idle).
    var isPaused: Bool {
        switch lifecycle.phase {
        case .pausedReady, .pausedCold, .interrupted: true
        case .idle, .stopped, .playing: false
        }
    }

    /// Something queued was made with other settings than the current ones (requests-6
    /// §3.3): an on-device sentence at another speed, or the first queued cloud item that is
    /// not a fallback's whose voice is no longer current for its sentence (another speed,
    /// another voice; a lower voice is current in the ranges handed on to it). Read after
    /// `refreshAudio` of the playhead's chapter.
    var queueHoldsStaleAudio: Bool {
        let rate = localRate
        let staleLocal = queue.contains { item in
            if case .local(let local) = item.content { return local.rate != rate }
            return false
        }
        if staleLocal { return true }
        guard let run = queue.lazy.compactMap(\.cloudRun).first(where: { !$0.layout.isFallback }) else { return false }
        let audio = book?.audio[run.chapterIndex]
        return audio?.isCurrent(run.layout.fingerprint, forSentence: run.requestedSentence) != true
    }

    /// Drops what is queued when it was made with other settings than the current ones, or
    /// when the on-device voice was chosen or given up while paused: the paused sentence
    /// starts again with the settings now in force (from its `cutPoint`). Reads the
    /// playhead chapter's audio first. True when it dropped the queue.
    func dropQueueIfStale() async -> Bool {
        await refreshAudio(chapter: playhead.chapterIndex)
        let stale = queueHoldsStaleAudio || onDeviceChoiceChangedWhilePaused
        onDeviceChoiceChangedWhilePaused = false
        guard stale else { return false }
        let resume = cutPoint
        await dropQueue()
        resetPlayback(at: resume)
        return true
    }
}
