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
        if let fallback = fallbackPlayhead { return fallback }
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

    /// A fallback (a download or the Short-term Buffer) playing as a source ranked below
    /// Current (after the grace, or while the cloud can't play), as the scheduler hears of
    /// it: like the on-device voice, so `HandoffPlanner` aims the first cloud piece ahead of
    /// it and the return comes at a covered boundary (design-3 §7.3 rule 6). A fallback
    /// ranked above Current is the first choice, not a lower source: nil, and the demand
    /// says `.playing`.
    var fallbackPlayhead: LocalVoicePlayhead? {
        guard let item = queue.first(where: \.hasStarted), case .cloud(let run) = item.content,
              let label = run.layout.fallback, preferences.playFirstOrder.ranks(.current, above: label.origin.source)
        else { return nil }
        let pace = BufferPolicy.defaultSecondsPerCharacter / max(run.layout.speed, 0.01)
        let runIndex = min(item.reached ?? 0, run.plan.sentences.count - 1)
        let entry = run.plan.firstEntry + runIndex
        let unitStart = run.layout.entryStarts.indices.contains(entry) ? run.layout.entryStarts[entry] : 0
        let remaining: TimeInterval
        if let next = CloudItemPlanner.nextUnitIndex(after: runIndex, plan: run.plan, layout: run.layout) {
            remaining = run.layout.entryStarts[run.plan.firstEntry + next] - unitStart - playedSecondsInSentence
        } else {
            remaining = sentenceDuration(at: playhead) - playedSecondsInSentence
        }
        return LocalVoicePlayhead(sentence: playhead, remainingSeconds: max(remaining, 0), secondsPerCharacter: pace)
    }

    // MARK: - Demand

    var demand: ListeningDemand {
        guard let book else {
            return ListeningDemand(
                bookID: nil, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), activity: .idle,
                // The scheduler plans and checks audio at each voice's own speed.
                rate: preferences.speeds.fallback, speeds: preferences.speeds.cloud, voice: voicePreference, speaksChapterTitles: preferences.speaksChapterTitles,
                skipsFrontMatter: preferences.skipsFrontMatter, configRevision: configRevision)
        }
        return ListeningDemand(
            bookID: book.bookID, playhead: playhead, playedSecondsInSentence: playedSecondsInSentence,
            activity: activity, rate: preferences.speeds.fallback, speeds: preferences.speeds.cloud,
            stayedSeconds: stayed.seconds(now: now),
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
                rate: currentRate, speedVoice: speedVoice, speeds: preferences.speeds, speedSupport: speedSupport,
                buffer: buffer, link: link, lastError: lastError)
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
            state: playState, voice: voiceInUse, rate: currentRate, speedVoice: speedVoice, speeds: preferences.speeds,
            speedSupport: speedSupport,
            chapterElapsedSeconds: timing.elapsed,
            chapterDurationSeconds: timing.duration, buffer: buffer, link: link,
            sleepTimer: sleepTimer.map {
                SleepTimerStatus(
                    setting: $0.setting, secondsLeft: $0.deadline.map { max($0 - now, 0) }, chapterEndsLeft: $0.chapterEndsLeft)
            },
            lastError: lastError, source: playingSource, notice: notice, hasListeningPosition: book.hasListeningPosition)
    }

    // MARK: - Play First: the status line and the notice (design-3 §8.9, C7)

    /// The status line's source: the item playing is a fallback's audio (a download or the
    /// Short-term Buffer) whose voice and speed are not the current voice's (a download of
    /// the current settings is current audio and shows nothing).
    var playingSource: PlayingSource? {
        guard let item = queue.first(where: \.hasStarted), case .cloud(let run) = item.content,
              let label = run.layout.fallback else { return nil }
        let current = book?.audio[run.chapterIndex]?.voices.first?.fingerprint
        if let fingerprint = run.layout.fingerprint, fingerprint == current { return nil }
        return PlayingSource(label)
    }

    /// What a notice compares with: the settings before a change, read before it is made.
    struct NoticeContext {
        /// The current voice's fingerprint of the playhead's chapter (the old settings), as a
        /// set (empty while the on-device voice was chosen).
        var fingerprints: Set<VoiceFingerprint>
        /// The config of the cloud item playing, if any.
        var playingConfigID: String?
    }

    func noticeContext() -> NoticeContext? {
        guard let audio = book?.audio[playhead.chapterIndex] else { return nil }
        return NoticeContext(
            fingerprints: Set(audio.voices.prefix(1).map(\.fingerprint)),
            playingConfigID: queue.first(where: \.hasStarted)?.cloudRun?.layout.configID)
    }

    /// Publishes the notice after a voice or speed change when the next sentences will not
    /// use the new setting (`SourceNotice.after`). Not in the background: the app is not in
    /// front (Siri), and the status line covers it. Lock-screen speed changes never get one
    /// (they do not come through here).
    func noticeAfterChange(_ change: SourceNotice.Change, before: NoticeContext?) {
        guard !isInBackground, let before, book != nil, let audio = book?.audio[playhead.chapterIndex] else { return }
        let playing = lifecycle.phase == .playing
        var index = playing ? max(unitLastSentence, playhead.sentenceIndex) + 1 : playhead.sentenceIndex
        var next: [SourceNotice.Sentence] = []
        while next.count < SourceNotice.lookahead, audio.sentences.indices.contains(index) {
            defer { index += 1 }
            guard !audio.sentences[index].isSkipped else { continue }
            next.append(noticeSentence(index, in: audio, change: change, before: before))
        }
        guard let found = SourceNotice.after(
            change: change, order: preferences.playFirstOrder, cloudCanPlay: cloudCanPlay, nextSentences: next,
            cannotPlayReason: cannotPlayReason, id: lastNoticeID &+ 1) else { return }
        // With the on-device voice chosen no download below Current plays, online or offline.
        if case .downloadBypassed = found.kind, voicePreference == .onDevice { return }
        lastNoticeID = found.id
        notice = found
        noticeDeadline = now + SourceNotice.displaySeconds
        armTimer()
    }

    private func noticeSentence(
        _ index: Int, in audio: ChapterAudio, change: SourceNotice.Change, before: NoticeContext
    ) -> SourceNotice.Sentence {
        // The fallback that would play it: the first source other than Current in the order
        // that covers it.
        let current = audio.voices.first?.fingerprint
        let placement = preferences.playFirstOrder.sources.lazy.filter { $0 != .current }.compactMap {
            audio.fallbackPlacement(forSentence: index, preferredVoice: current, source: $0)
        }.first
        let fallback = placement.map { audio.fallbacks[$0.fallbackIndex] }
        var matchesNew = false
        if let fallback, let current {
            switch change {
            case .speed:
                // The chapter's audio may not show the new speed yet: the speed decides.
                let speaks = SpeedSupport.cloudVoice(named: current.voice).speaks(at: preferences.speeds.speed(of: speedVoice))
                matchesNew = fallback.fingerprint.isSameVoice(as: current) && abs(fallback.speed - speaks) < 0.001
            case .voice:
                matchesNew = fallback.fingerprint == current
            }
        }
        let previous = audio.fallbacks.first { fallback in
            fallback.downloadID != nil && before.fingerprints.contains(fallback.fingerprint)
                && fallback.coverage.location(covering: index) != nil
        }
        return SourceNotice.Sentence(
            download: fallback.map(Self.label), downloadMatchesNewSettings: matchesNew,
            previousSettingsDownload: previous.map(Self.label))
    }

    static func label(_ fallback: SourcedCoverage) -> FallbackAudioLabel {
        FallbackAudioLabel(origin: fallback.origin, voiceName: fallback.voiceName, speed: fallback.speed)
    }

    /// Why the cloud can't play, as a notice says it: no path (or only a satellite one),
    /// else every config out of free characters; nil for other reasons.
    var cannotPlayReason: SourceNotice.CannotPlayReason? {
        switch link.path {
        case .offline, .satelliteOnly: return .offline
        case .unproven, .usable: break
        }
        let states = link.configs.map(\.state)
        if !states.isEmpty, states.allSatisfy({ $0 == .quotaSuspected || $0 == .quotaExhausted }) { return .outOfQuota }
        return nil
    }

    /// The new settings are heard: an item of current audio (or the on-device voice) starts,
    /// so the notice goes at once.
    func clearNoticeIfNewSettingsHeard(_ item: QueuedItem) {
        guard notice != nil, pendingVoiceChange == nil else { return }
        if case .cloud(let run) = item.content, run.layout.isFallback { return }
        if case .titlePause = item.content { return }
        clearNotice()
    }

    func clearNotice() {
        notice = nil
        noticeDeadline = nil
        armTimer()
    }

    /// Play First changed (`apply`): what is queued is chosen again by the new order, and
    /// assembly goes on.
    func playFirstChanged() async {
        guard book != nil else { return }
        for chapter in Set(queue.map(\.chapterIndex) + [assembly.next.chapterIndex]).sorted() {
            if let audio = book?.audio[chapter] { await revalidateQueue(in: audio) }
        }
        await fillQueue()
        await afterFill()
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
        BufferPolicy.defaultSecondsPerCharacter / max(currentSpeed, 0.01)
    }

    private static func duration(of sentence: TTSSentence, at index: Int, in audio: ChapterAudio?, pace: Double) -> TimeInterval {
        guard !sentence.isSkipped else { return 0 }
        for voice in audio?.voices ?? [] {
            if let duration = voice.coverage.duration(ofSentence: index) { return duration }
        }
        return Double(sentence.characterCount) * pace
    }

    // MARK: - Speed

    /// Whose speed the player shows and sets (requests-6 decision 49): the voice playing
    /// now, or the current voice while paused. The on-device voice while one of its
    /// sentences plays, while it has taken over, while it was chosen, while no cloud audio
    /// can come, or before the scheduler has named a config; otherwise the config in use
    /// (an item of current audio playing names it when the scheduler has not). A fallback
    /// playing (a download or the Short-term Buffer at its own speed) reports the current
    /// voice; the status line names the fallback's speed.
    var speedVoice: SpeedVoice {
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .local: return .onDevice
            case .cloud(let run) where !run.layout.isFallback:
                return .cloud(configID: link.activeConfigID ?? run.layout.configID)
            case .cloud, .titlePause: break
            }
        }
        if isHandedOff || voicePreference == .onDevice { return .onDevice }
        if case .unavailable = link.outlook { return .onDevice }
        return link.activeConfigID.map { .cloud(configID: $0) } ?? .onDevice
    }

    /// The speed the user set for `speedVoice` (`PlaybackRate.range`).
    var currentRate: Double {
        preferences.speeds.speed(of: speedVoice)
    }

    /// The speed `speedVoice` speaks at: `currentRate` as its voice can make it.
    var currentSpeed: Double {
        speedSupport.speaks(at: currentRate)
    }

    /// What speeds `speedVoice` can make (design-2 §1.1): the on-device voice's, or the
    /// cloud voice's (of the item of current audio playing, else of the config in use).
    var speedSupport: SpeedSupport {
        #if DEBUG
        if let speedSupportOverride { return speedSupportOverride }
        #endif
        switch speedVoice {
        case .onDevice:
            return onDeviceSpeedSupport
        case .cloud:
            if let item = queue.first(where: \.hasStarted), case .cloud(let run) = item.content, !run.layout.isFallback {
                return .cloudVoice(named: run.layout.voiceName)
            }
            if let voice = link.activeVoice { return .cloudVoice(named: voice.voice) }
            return onDeviceSpeedSupport
        }
    }

    var onDeviceSpeedSupport: SpeedSupport {
        .onDevice(maximumRate: dependencies.localVoices.maximumRate)
    }

    /// The speed the on-device voice renders at: its own speed (requests-6 decision 49), at
    /// most its fastest.
    var localRate: Double {
        onDeviceSpeedSupport.speaks(at: preferences.speeds.onDevice)
    }

    /// The speed of the audio heard now: the item playing was made at it (a cloud piece's
    /// fingerprint, an on-device sentence's render). With nothing playing, the speed the
    /// voice in use would speak at.
    var audibleSpeed: Double {
        if let item = queue.first(where: \.hasStarted) {
            switch item.content {
            case .cloud(let run): return run.layout.fingerprint == nil ? currentRate : run.layout.speed
            case .local(let local): return local.rate
            case .titlePause: break
            }
        }
        return currentSpeed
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
