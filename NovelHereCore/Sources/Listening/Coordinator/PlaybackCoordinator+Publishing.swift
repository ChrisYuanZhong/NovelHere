import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// What others see: the snapshot for the screens (PLAN 10), Now Playing (PLAN 6.9), and the
// demand for the scheduler.
extension PlaybackCoordinator {
    /// After every piece of work in the gate: the sleep timer counting or held as what plays
    /// now says (decision 119), the demand when it changed, Now Playing when what it shows
    /// changed, the snapshot (both with the chapter's timing, read once).
    ///
    /// `endingListenerCommand`: this is the last of a command the listener waited for
    /// (`waitedForByTheListener`): its snapshot is the one that takes back the sign of a
    /// chapter it waited for (`publishSnapshot`).
    func refreshOutputs(endingListenerCommand: Bool = false) async {
        await updateSleepTimerClock()
        await sendDemand(force: false)
        let timing = bookTiming()
        await publishNowPlaying(force: false, timing: timing)
        publishSnapshot(timing: timing, endingListenerCommand: endingListenerCommand)
    }

    // MARK: - Play state

    var playState: PlayState {
        guard book != nil else { return .idle }
        if hasEnded { return .ended }
        guard lifecycle.phase == .playing else { return .paused }
        if stallSince != nil { return .waitingForNetwork }
        if let item = playingItem {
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
        if let item = playingItem, case .local(let local) = item.content {
            return LocalVoicePlayhead(
                sentence: local.position, remainingSeconds: local.duration - playedSecondsInSentence,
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
        guard let item = playingItem, case .cloud(let run) = item.content,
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
                rate: preferences.speeds.fallback, speeds: preferences.speeds.cloud, voice: voicePreference,
                speaksChapterTitles: preferences.speaksChapterTitles, skipsFrontMatter: preferences.skipsFrontMatter,
                configRevision: configRevision, voiceSwitch: voiceSwitch)
        }
        return ListeningDemand(
            bookID: book.bookID, playhead: playhead, playedSecondsInSentence: playedSecondsInSentence,
            activity: activity, rate: preferences.speeds.fallback, speeds: preferences.speeds.cloud,
            stayedSeconds: stayed.seconds(now: now),
            seekGeneration: seekGeneration, previousSentenceRequested: previousSentenceRequested, voice: voicePreference,
            speaksChapterTitles: preferences.speaksChapterTitles, skipsFrontMatter: preferences.skipsFrontMatter,
            ramp: ramp, trace: trace?.demandTrace, configRevision: configRevision, voiceSwitch: voiceSwitch,
            // The same place in stored coordinates (decision 121): the scheduler may hold the
            // chapter split otherwise for a moment after its text replacements changed. For a
            // playhead that still counts in a split no longer held (`HeldTextAnchor.isPlaced`),
            // the place it was at.
            playheadStoredOffset: (book.storedPosition(of: playhead) ?? unplacedTextAnchor?.position)?.position.utf16Offset)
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
            && (demand.stayedSeconds < Self.stayRampSeconds || (demand.activity.localVoice != nil && cloudMayHandBack))
        stayRefreshDeadline = refreshes ? now + Self.stayRefreshDelay(stayed: demand.stayedSeconds) : nil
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
    static let stayRampRefreshSeconds = SeekBuyingDefaults.stayRefreshSeconds

    /// A cloud piece may still come to take over from the on-device voice: the scheduler
    /// does not say the cloud is unavailable (no config, the on-device voice chosen, none
    /// usable, the store unavailable). Otherwise the on-device voice's refresh aims nothing.
    var cloudMayHandBack: Bool {
        if case .unavailable = link.outlook { return false }
        return true
    }

    /// When the refresh after a demand with `stayed` seconds stayed is due:
    /// `stayRampRefreshSeconds` later, or as the time stayed passes 3 s
    /// (`SeekBuyingDefaults.secondPieceAfterSeconds`: where the ramp's second piece and a
    /// retune's First Request become due) when that comes first, so that neither waits for
    /// the next refresh. A retune's First Request is sent 3 s into a first step of about
    /// 4.8 s (decision 85), so a second's lateness would leave too little for its first
    /// byte. The time stayed is whole milliseconds (`StayedTime.seconds`), so the demand
    /// sent at the mark carries the mark itself however the clock's arithmetic rounds.
    static func stayRefreshDelay(stayed: TimeInterval) -> TimeInterval {
        let untilMark = SeekBuyingDefaults.secondPieceAfterSeconds - stayed
        guard untilMark > 0 else { return stayRampRefreshSeconds }
        return min(stayRampRefreshSeconds, untilMark)
    }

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

    /// What Now Playing shows now; `timing` is `bookTiming()`, read here when not given.
    func nowPlayingInfo(timing: ChapterTime? = nil) -> NowPlayingInfo? {
        guard showsNowPlaying, let book else { return nil }
        let state: NowPlayingState = switch playState {
        case .playing, .onDeviceVoice: .playing
        case .loading, .waitingForNetwork: .buffering
        case .paused, .ended: .paused
        case .idle: .stopped
        }
        let timing = timing ?? bookTiming()
        return NowPlayingInfo(
            bookID: book.bookID, bookTitle: book.outline.metadata.title, author: book.outline.metadata.author,
            chapterTitle: playheadChapterTitle ?? "",
            sentence: preferences.showsSentenceLyrics ? lyricLine()?.text : nil,
            chapterIndex: playhead.chapterIndex,
            chapterCount: book.outline.chapters.count, elapsedSeconds: timing.elapsed, durationSeconds: timing.duration,
            rate: state == .playing ? audibleSpeed : 0, state: state, isOnDeviceVoice: playState == .onDeviceVoice)
    }

    /// Publishes Now Playing when what it shows changed (state, chapter, the sentence, rate,
    /// the voice) or when `force` (a seek, a lifecycle step); the system moves the elapsed
    /// time on by itself in between. With Show Sentence as Lyrics on (decision 75), the
    /// sentence's line makes it once per line while audio plays (once per sentence for a
    /// short one), each time with the elapsed time read then. Nothing after a stop until
    /// the next open or play.
    func publishNowPlaying(force: Bool, timing: ChapterTime? = nil) async {
        guard let info = nowPlayingInfo(timing: timing) else { return }
        if !force, let last = publishedNowPlaying, last.showsTheSame(as: info) { return }
        publishedNowPlaying = info
        await dependencies.nowPlaying.publish(info)
    }

    // MARK: - Snapshot

    /// The sign of a chapter waited for (`chapterWait`) goes with it. A sign shown for a
    /// read that has ended stays in the snapshots made while a command of the listener's
    /// about that book is given and not yet done (`readChapter`): work that ends ahead of
    /// the command (the rule change whose read gave way to it) does not take it back, or
    /// the players would say "Paused" with the error from before between "Applying
    /// replacements…" and the command's result. The command's last snapshot
    /// (`endingListenerCommand`) says what is true then, in one piece with its result.
    func publishSnapshot(timing: ChapterTime? = nil, endingListenerCommand: Bool = false) {
        var snapshot = makeSnapshot(timing: timing)
        snapshot.chapterWait = chapterWait
        if chapterWait == nil, !endingListenerCommand, let shown = currentSnapshot.chapterWait,
           listenerCommands.contains(where: { ($0 ?? book?.bookID) == shown.bookID }) {
            snapshot.chapterWait = shown
        }
        snapshot.isPlayWaiting = playWaits(for: snapshot.chapterWait)
        snapshot.isPlayStarting = playStarts
        snapshot.isWaitWorded = wordsWait(in: snapshot.state)
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        snapshotBroadcaster.yield(snapshot)
    }

    /// Tells the screens that the listener waits for a chapter (the sign of `readChapter`),
    /// or no longer does (a read that ended with no command of the listener's under way).
    /// Only that part of the snapshot changes: the work is halfway, and the rest of what it
    /// changed so far is not shown before it is done.
    func publishChapterWait(_ wait: ChapterWait?) {
        chapterWait = wait
        let playWaits = playWaits(for: wait)
        guard currentSnapshot.chapterWait != wait || currentSnapshot.isPlayWaiting != playWaits else { return }
        currentSnapshot.chapterWait = wait
        currentSnapshot.isPlayWaiting = playWaits
        snapshotBroadcaster.yield(currentSnapshot)
    }

    /// Whether the wait shown as `wait` is a play's (`NowPlayingSnapshot.isPlayWaiting`): a
    /// play is given and not yet carried out (`playsGiven`), and it is of the book whose
    /// chapter is waited for: the open book, or the book a play names and opens first
    /// (`playsOfBooksGiven`, `play(bookID:at:)`), which is not the open one yet.
    func playWaits(for wait: ChapterWait?) -> Bool {
        guard let wait else { return false }
        return isPlayGiven(ofBook: wait.bookID)
    }

    private func isPlayGiven(ofBook bookID: String) -> Bool {
        if playsOfBooksGiven.contains(bookID) { return true }
        return playsGiven > playsOfBooksGiven.count && bookID == book?.bookID
    }

    /// `NowPlayingSnapshot.isPlayStarting`.
    private var playStarts: Bool {
        guard let book, pausesGiven == 0 else { return false }
        return isPlayGiven(ofBook: book.bookID) || activationRetry?.play != nil
    }

    /// Tells the screens at once that a play was given, or that a Pause was given to end it
    /// (a command publishes its snapshot only when it is done). Only that part of the
    /// snapshot changes, as in `publishChapterWait`.
    func publishPlayStarting() {
        guard currentSnapshot.isPlayStarting != playStarts else { return }
        currentSnapshot.isPlayStarting = playStarts
        snapshotBroadcaster.yield(currentSnapshot)
    }

    /// Whether a snapshot in `state` says its wait in words (`NowPlayingSnapshot
    /// .isWaitWorded`): from `waitWordShownAfter` after the wait began, loading and waiting
    /// for the network being one wait.
    private func wordsWait(in state: PlayState) -> Bool {
        guard state == .loading || state == .waitingForNetwork else {
            waitWord?.cancel()
            waitWord = nil
            isWaitWorded = false
            return false
        }
        if waitWord == nil {
            let shownAfter = waitWordShownAfter
            waitWord = Task { [weak self] in
                do { try await Task.sleep(for: shownAfter) } catch { return }
                // Audio may have started as the sleep ended.
                guard !Task.isCancelled, let self else { return }
                self.isWaitWorded = true
                self.currentSnapshot.isWaitWorded = true
                self.snapshotBroadcaster.yield(self.currentSnapshot)
            }
        }
        return isWaitWorded
    }

    /// A play given is no longer (`playsGiven`): it was carried out, failed or gave way.
    /// Its last snapshot was made while it still counted; when that one keeps the sign of
    /// the wait for the command that took the play's place (a move in the same book), it
    /// must not go on saying that a play waits, nor that one starts.
    ///
    /// `bookID`: the book the play named (`playsOfBooksGiven`), nil for one of the open book.
    func playGivenEnded(about bookID: String? = nil) {
        playsGiven -= 1
        if let bookID, let index = playsOfBooksGiven.firstIndex(of: bookID) { playsOfBooksGiven.remove(at: index) }
        let playWaits = currentSnapshot.isPlayWaiting && playWaits(for: currentSnapshot.chapterWait)
        guard currentSnapshot.isPlayWaiting != playWaits || currentSnapshot.isPlayStarting != playStarts else { return }
        currentSnapshot.isPlayWaiting = playWaits
        currentSnapshot.isPlayStarting = playStarts
        snapshotBroadcaster.yield(currentSnapshot)
    }

    private func makeSnapshot(timing: ChapterTime?) -> NowPlayingSnapshot {
        guard let book else {
            return NowPlayingSnapshot(
                rate: currentRate, speedVoice: speedVoice, speeds: preferences.speeds, speedSupport: speedSupport,
                audibleSpeed: audibleSpeed, buffer: buffer, link: link, lastError: lastError, activeBookID: activeBookID)
        }
        // Held, or let go at a change of pronunciations: the sentences are the same.
        let chapter = book.shown(playhead.chapterIndex)
        var highlight = chapter.flatMap { chapter -> HighlightedSentence? in
            guard chapter.sentences.indices.contains(playhead.sentenceIndex) else { return nil }
            let last = min(max(unitLastSentence, playhead.sentenceIndex), chapter.sentences.count - 1)
            return HighlightedSentence(
                chapterIndex: playhead.chapterIndex, sentenceIndex: playhead.sentenceIndex,
                utf16Range: chapter.sentences[playhead.sentenceIndex].sentence.range.lowerBound
                    ..< chapter.sentences[last].sentence.range.upperBound,
                storedRange: chapter.storedRange(ofSentences: playhead.sentenceIndex..<last + 1))
        }
        let timing = timing ?? bookTiming()
        if chapter != nil {
            // What the next snapshots show of this place while nothing is known of its
            // chapter.
            let shown = bookTiming()
            shownPlace = ShownPlace(
                bookID: book.bookID, playhead: playhead, sentence: highlight, text: playheadText(),
                bookElapsed: shown.elapsed, bookDuration: shown.duration,
                playedSeconds: playedSecondsInSentence, unitSeconds: playheadUnitSeconds())
        } else {
            highlight = heldShownPlace?.sentence
        }
        return NowPlayingSnapshot(
            book: OpenBook(
                bookID: book.bookID, title: book.outline.metadata.title, author: book.outline.metadata.author,
                chapterCount: book.outline.chapters.count),
            chapterIndex: playhead.chapterIndex, chapterTitle: playheadChapterTitle, sentence: highlight,
            sentenceText: NowPlayingLine.make(shownPlayheadText()), sentenceLine: lyricLine()?.text, state: playState, voice: voiceInUse, rate: currentRate,
            speedVoice: speedVoice, speeds: preferences.speeds, speedSupport: speedSupport,
            chapterElapsedSeconds: timing.elapsed, chapterDurationSeconds: timing.duration, audibleSpeed: audibleSpeed,
            buffer: buffer, link: link,
            sleepTimer: sleepTimer.map {
                SleepTimerStatus(
                    setting: $0.setting, secondsLeft: $0.secondsLeft(now: now), chapterEndsLeft: $0.chapterEndsLeft,
                    isCounting: $0.isCounting)
            },
            lastError: lastError, source: playingSource, notice: notice, expiredNoticeID: expiredNoticeID,
            hasListeningPosition: book.hasListeningPosition,
            activeBookID: activeBookID)
    }

    /// `shownPlace` while it counts: the playhead is the one it was shown for, and nothing
    /// is known of its chapter (not held, and no copy kept of it: `BookSession.shown`).
    var heldShownPlace: ShownPlace? {
        guard let shown = shownPlace, let book, shown.bookID == book.bookID, shown.playhead == playhead,
              book.shown(playhead.chapterIndex) == nil else { return nil }
        return shown
    }

    /// The text of the playhead's unit as the screens show it: `playheadText`, or what was
    /// last shown of it while its chapter is not held (`ShownPlace`).
    func shownPlayheadText() -> String? {
        playheadText() ?? heldShownPlace?.text
    }

    public func updatePDFNavigation(_ outline: BookOutline) async {
        guard book?.bookID == outline.bookID, outline.format == .pdf else { return }
        book?.outline.pdfNavigation = outline.pdfNavigation
        book?.outline.toc = outline.toc
        publishSnapshot()
        await publishNowPlaying(force: true)
    }

    /// The playhead chapter's title (the outline lists the chapters in index order).
    private var playheadChapterTitle: String? {
        guard let chapters = book?.outline.chapters, chapters.indices.contains(playhead.chapterIndex) else { return nil }
        if let navigation = book?.outline.pdfNavigation {
            let place = book?.storedPosition(of: playhead)?.position ?? unplacedTextAnchor?.position.position
                ?? TextPosition(chapterIndex: playhead.chapterIndex)
            return navigation.entry(at: place)?.title ?? ""
        }
        return chapters[playhead.chapterIndex].title
    }

    var voiceInUse: VoiceInUse? {
        if let item = playingItem {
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
