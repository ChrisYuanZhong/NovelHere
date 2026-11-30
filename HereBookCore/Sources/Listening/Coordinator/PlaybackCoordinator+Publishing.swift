import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// What others see: the snapshot for the screens (PLAN 10), Now Playing (PLAN 6.9), and the
// demand for the scheduler.
extension PlaybackCoordinator {
    /// After every piece of work in the gate: the demand when it changed, Now Playing when
    /// what it shows changed, the snapshot.
    func refreshOutputs() async {
        await sendDemand(force: false)
        await publishNowPlaying(force: false)
        publishSnapshot()
    }

    // MARK: - Play state

    var playState: PlayState {
        guard book != nil else { return .idle }
        if hasEnded { return .ended }
        guard lifecycle.phase == .playing else { return .paused }
        if stallSince != nil { return .waitingForNetwork }
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .local: return .onDeviceVoice
            case .cloud: return .playing
            case .titlePause: return lastAudibleWasLocal ? .onDeviceVoice : .playing
            }
        }
        if isHandedOff, !speech.isUnavailable { return .onDeviceVoice }
        if waitingSince != nil { return .waitingForNetwork }
        return .loading
    }

    var activity: ListeningActivity {
        guard book != nil else { return .idle }
        switch lifecycle.phase {
        case .idle:
            return .idle
        case .stopped:
            // Opened and not played yet is a pause; after an explicit stop nothing is wanted.
            return showsNowPlaying ? .paused : .idle
        case .pausedReady, .pausedCold, .interrupted:
            return .paused
        case .playing:
            if let local = localPlayhead { return .localVoice(local) }
            if let since = waitingSince ?? stallSince { return .waitingForNetwork(since: since) }
            return .playing
        }
    }

    /// Where the on-device voice is while it speaks, in wall-clock seconds
    /// (`LocalVoicePlayhead`): its audio is made at the speed and played at 1x, so audio
    /// seconds are listening seconds (design-2 §1.7), with the pace measured on its renders
    /// at the current speed.
    var localPlayhead: LocalVoicePlayhead? {
        let secondsPerCharacter = speech.secondsPerCharacter(at: localRate)
        if let item = queue.first(where: \.hasStarted), case .local(let local) = item.content {
            return LocalVoicePlayhead(
                sentence: local.position, remainingSeconds: (local.duration - playedSecondsInSentence) / Self.renderRate,
                secondsPerCharacter: secondsPerCharacter)
        }
        guard isHandedOff, !speech.isUnavailable else { return nil }
        // Nothing spoken yet: the sentence it is about to speak.
        let next = queue.lazy.compactMap { item -> SentencePosition? in
            if case .local(let local) = item.content { return local.position }
            return nil
        }.first ?? speech.pending?.position ?? playhead
        let characters = book?.chapters[next.chapterIndex].flatMap { chapter in
            chapter.sentences.indices.contains(next.sentenceIndex) ? chapter.sentences[next.sentenceIndex].characterCount : nil
        } ?? 0
        return LocalVoicePlayhead(
            sentence: next, remainingSeconds: Double(characters) * secondsPerCharacter,
            secondsPerCharacter: secondsPerCharacter)
    }

    // MARK: - Demand

    var demand: ListeningDemand {
        guard let book else {
            return ListeningDemand(
                bookID: nil, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), activity: .idle,
                // The scheduler plans and checks audio at the synthesis speed.
                rate: preferences.rate, voice: voicePreference, speaksChapterTitles: preferences.speaksChapterTitles,
                skipsFrontMatter: preferences.skipsFrontMatter, configRevision: configRevision)
        }
        return ListeningDemand(
            bookID: book.bookID, playhead: playhead, playedSecondsInSentence: playedSecondsInSentence,
            activity: activity, rate: preferences.rate, stayedSeconds: stayed.seconds(now: now),
            seekGeneration: seekGeneration, previousSentenceRequested: previousSentenceRequested, voice: voicePreference,
            speaksChapterTitles: preferences.speaksChapterTitles, skipsFrontMatter: preferences.skipsFrontMatter,
            ramp: ramp, trace: trace?.demandTrace, configRevision: configRevision)
    }

    /// `SynthesisScheduling.update`: forced at every boundary and command, otherwise when a
    /// field other than the time stayed changed (an activity change, for one). While the
    /// stay ramp runs, and while the on-device voice speaks, it is sent again
    /// `stayRampRefreshSeconds` after the last one.
    func sendDemand(force: Bool) async {
        await send(demand, force: force)
    }

    /// `sendDemand` for a demand made elsewhere (the play command's early one, F3).
    func send(_ demand: ListeningDemand, force: Bool) async {
        if !force, let last = lastDemand, last.ignoringStayedTime == demand.ignoringStayedTime { return }
        lastDemand = demand
        let refreshes = demand.activity.isAudible
            && (demand.stayedSeconds < Self.stayRampSeconds || demand.activity.localVoice != nil)
        stayRefreshDeadline = refreshes ? now + Self.stayRampRefreshSeconds : nil
        armTimer()
        if demand.trace != nil { traceStage(.demandSent) }
        await dependencies.scheduler.update(demand)
    }

    /// How often the time stayed reaches the scheduler while audio is audible in the stay
    /// ramp, also inside a long sentence. The scheduler hears that time only through the
    /// demand, and its planner buys the second piece 3 s after a seek or cold start and lets
    /// the ahead target grow as 4 x the time stayed (PLAN 6.2); sent at sentence boundaries
    /// only, a sentence of 15 s would hold the target at the first piece and let the buffer
    /// run out. While the on-device voice speaks, the same refresh keeps its playhead's
    /// time left in the sentence current, which the hand-off piece is aimed by (PLAN 6.7
    /// hand-off step 1: "the first sentence that begins at least the lead from now").
    static let stayRampRefreshSeconds: TimeInterval = 1

    /// The time stayed at which the ahead target reaches the first 5 minutes and stops
    /// growing with it (PLAN 6.2, 6.3: about 75 s).
    static let stayRampSeconds = SeekBuyingDefaults.rampTargetSeconds / SeekBuyingDefaults.aheadGrowthFactor

    /// The refresh is due: the position is read (the time into the sentence goes with the
    /// demand) and the demand sent, unless reaching a new sentence sent it already.
    func refreshStay() async {
        stayRefreshDeadline = nil
        _ = await readPosition()
        if stayRefreshDeadline == nil { await sendDemand(force: true) }
    }

    // MARK: - Now Playing

    func nowPlayingInfo() -> NowPlayingInfo? {
        guard showsNowPlaying, let book else { return nil }
        let state: NowPlayingState = switch playState {
        case .playing, .onDeviceVoice: .playing
        case .loading, .waitingForNetwork: .buffering
        case .paused, .ended: .paused
        case .idle: .stopped
        }
        let timing = bookTiming()
        let chapter = book.outline.chapters.first { $0.index == playhead.chapterIndex }
        return NowPlayingInfo(
            bookID: book.bookID, bookTitle: book.outline.metadata.title, author: book.outline.metadata.author,
            chapterTitle: chapter?.title ?? "", chapterIndex: playhead.chapterIndex,
            chapterCount: book.outline.chapters.count, elapsedSeconds: timing.elapsed, durationSeconds: timing.duration,
            rate: state == .playing ? audibleSpeed : 0, state: state, isOnDeviceVoice: playState == .onDeviceVoice)
    }

    /// Publishes Now Playing when what it shows changed (state, chapter, rate, the voice) or
    /// when `force` (a seek, a lifecycle step); the system moves the elapsed time on by
    /// itself in between. Nothing after a stop until the next open or play.
    func publishNowPlaying(force: Bool) async {
        guard let info = nowPlayingInfo() else { return }
        if !force, let last = publishedNowPlaying, last.showsTheSame(as: info) { return }
        publishedNowPlaying = info
        await dependencies.nowPlaying.publish(info)
    }

    // MARK: - Snapshot

    func publishSnapshot() {
        let snapshot = makeSnapshot()
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        snapshotBroadcaster.yield(snapshot)
    }

    private func makeSnapshot() -> NowPlayingSnapshot {
        guard let book else {
            return NowPlayingSnapshot(
                rate: preferences.rate, speedSupport: speedSupport, buffer: buffer, link: link, lastError: lastError)
        }
        let chapter = book.chapters[playhead.chapterIndex]
        let highlight = chapter.flatMap { chapter -> HighlightedSentence? in
            guard chapter.sentences.indices.contains(playhead.sentenceIndex) else { return nil }
            let last = min(max(unitLastSentence, playhead.sentenceIndex), chapter.sentences.count - 1)
            return HighlightedSentence(
                chapterIndex: playhead.chapterIndex, sentenceIndex: playhead.sentenceIndex,
                utf16Range: chapter.sentences[playhead.sentenceIndex].sentence.range.lowerBound
                    ..< chapter.sentences[last].sentence.range.upperBound)
        }
        let timing = bookTiming()
        let outlineChapter = book.outline.chapters.first { $0.index == playhead.chapterIndex }
        return NowPlayingSnapshot(
            book: OpenBook(
                bookID: book.bookID, title: book.outline.metadata.title, author: book.outline.metadata.author,
                chapterCount: book.outline.chapters.count),
            chapterIndex: playhead.chapterIndex, chapterTitle: outlineChapter?.title, sentence: highlight,
            state: playState, voice: voiceInUse, rate: preferences.rate, speedSupport: speedSupport,
            chapterElapsedSeconds: timing.elapsed,
            chapterDurationSeconds: timing.duration, buffer: buffer, link: link,
            sleepTimer: sleepTimer.map {
                SleepTimerStatus(
                    setting: $0.setting, secondsLeft: $0.deadline.map { max($0 - now, 0) }, chapterEndsLeft: $0.chapterEndsLeft)
            },
            lastError: lastError)
    }

    var voiceInUse: VoiceInUse? {
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .local(let local): return .onDevice(voiceID: local.voice.id, name: local.voice.name)
            case .cloud(let run): return .cloud(configID: run.layout.configID, voice: run.layout.voiceName)
            case .titlePause: break
            }
        }
        if isHandedOff, let voice = speech.lastVoice { return .onDevice(voiceID: voice.id, name: voice.name) }
        if let configID = link.activeConfigID, let voice = link.activeVoice { return .cloud(configID: configID, voice: voice.voice) }
        // No cloud audio can come (no config, no consent, the on-device voice chosen): the
        // on-device voice will speak, also after a relaunch before anything has played.
        if case .unavailable = link.outlook, let voice = speech.expectedVoice {
            return .onDevice(voiceID: voice.id, name: voice.name)
        }
        return nil
    }

    // MARK: - Chapter timing

    /// Listening seconds of the playhead's chapter at the current speed: heard so far and in
    /// all (design-2 §1.7: the audio is made at the speed, so nothing divides by it). Stored
    /// audio of the current voices says how long a sentence is where there is some;
    /// elsewhere its characters at the default pace at the speed.
    func chapterTiming() -> (elapsed: TimeInterval, duration: TimeInterval?) {
        guard let chapter = book?.chapters[playhead.chapterIndex] else { return (0, nil) }
        let sentences = chapter.sentences(speakingTitle: preferences.speaksChapterTitles)
        let audio = book?.audio[playhead.chapterIndex]
        let pace = defaultPace
        var elapsed: TimeInterval = 0
        var total: TimeInterval = 0
        for (index, sentence) in sentences.enumerated() {
            let duration = Self.duration(of: sentence, at: index, in: audio, pace: pace)
            if index < playhead.sentenceIndex { elapsed += duration }
            total += duration
        }
        return (elapsed + playedSecondsInSentence, total)
    }

    /// The chapter in book time (design-2 §1.7, owner question 11): `chapterTiming` times the
    /// speed of the audio heard (`audibleSpeed`), so that the lock screen and the player,
    /// which move the elapsed time on at the published rate, keep in step with the audio.
    /// Parts not stored are estimated at 1x.
    func bookTiming() -> (elapsed: TimeInterval, duration: TimeInterval?) {
        let timing = chapterTiming()
        let speed = audibleSpeed
        return (timing.elapsed * speed, timing.duration.map { $0 * speed })
    }

    /// Listening seconds of a sentence as far as it is known.
    func sentenceDuration(at position: SentencePosition) -> TimeInterval {
        guard let chapter = book?.chapters[position.chapterIndex] else { return 0 }
        let sentences = chapter.sentences(speakingTitle: preferences.speaksChapterTitles)
        guard sentences.indices.contains(position.sentenceIndex) else { return 0 }
        return Self.duration(
            of: sentences[position.sentenceIndex], at: position.sentenceIndex, in: book?.audio[position.chapterIndex],
            pace: defaultPace)
    }

    /// Listening seconds per character of display text in the playhead's chapter, from the
    /// stored audio of the current voices, which is made at the speed
    /// (`SeekUnits.secondsPerCharacter`); without any, the default pace at the speed.
    func audioSecondsPerCharacter() -> Double {
        guard let chapter = book?.chapters[playhead.chapterIndex], let audio = book?.audio[playhead.chapterIndex] else {
            return defaultPace
        }
        var seconds: TimeInterval = 0
        var characters = 0
        for index in chapter.sentences.indices {
            for voice in audio.voices {
                if let duration = voice.coverage.duration(ofSentence: index), duration > 0 {
                    seconds += duration
                    characters += chapter.sentences[index].sentence.range.count
                    break
                }
            }
        }
        return characters > 0 ? seconds / Double(characters) : defaultPace
    }

    /// The default pace at the speed the voice in use speaks at: listening seconds per
    /// character of text not stored (design-2 §1.7: the 1x seed divided by the speed).
    var defaultPace: Double {
        BufferPolicy.defaultSecondsPerCharacter / max(speedSupport.speaks(at: preferences.rate), 0.01)
    }

    private static func duration(of sentence: TTSSentence, at index: Int, in audio: ChapterAudio?, pace: Double) -> TimeInterval {
        guard !sentence.isSkipped else { return 0 }
        for voice in audio?.voices ?? [] {
            if let duration = voice.coverage.duration(ofSentence: index) { return duration }
        }
        return Double(sentence.characterCount) * pace
    }

    // MARK: - Speed

    /// What speeds the voice in use can make (design-2 §1.1): the voice of the item playing;
    /// with nothing playing, the on-device voice while it has taken over or no cloud audio
    /// can come, else the cloud voice in use; before the scheduler has named one, the
    /// on-device voice.
    var speedSupport: SpeedSupport {
        #if DEBUG
        if let speedSupportOverride { return speedSupportOverride }
        #endif
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .cloud(let run): return .cloudVoice(named: run.layout.voiceName)
            case .local: return onDeviceSpeedSupport
            case .titlePause: break
            }
        }
        if isHandedOff { return onDeviceSpeedSupport }
        if case .unavailable = link.outlook { return onDeviceSpeedSupport }
        if let voice = link.activeVoice { return .cloudVoice(named: voice.voice) }
        return onDeviceSpeedSupport
    }

    var onDeviceSpeedSupport: SpeedSupport {
        .onDevice(maximumRate: dependencies.localVoices.maximumRate)
    }

    /// The speed the on-device voice renders at: the listening speed, at most its fastest.
    var localRate: Double {
        onDeviceSpeedSupport.speaks(at: preferences.rate)
    }

    /// The speed of the audio heard now: the item playing was made at it (a cloud piece's
    /// fingerprint, an on-device sentence's render). With nothing playing, the speed the
    /// voice in use would speak at.
    var audibleSpeed: Double {
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .cloud(let run): return run.layout.fingerprint == nil ? preferences.rate : run.layout.speed
            case .local(let local): return local.rate
            case .titlePause: break
            }
        }
        return speedSupport.speaks(at: preferences.rate)
    }
}

extension ListeningDemand {
    /// The demand without `stayedSeconds`, which changes with every reading of the clock.
    var ignoringStayedTime: ListeningDemand {
        var copy = self
        copy.stayedSeconds = 0
        return copy
    }
}

extension NowPlayingInfo {
    /// Everything but the times, which the system extrapolates with `rate`.
    func showsTheSame(as other: NowPlayingInfo) -> Bool {
        var mine = self
        var theirs = other
        mine.elapsedSeconds = 0
        mine.durationSeconds = nil
        theirs.elapsedSeconds = 0
        theirs.durationSeconds = nil
        return mine == theirs
    }
}
