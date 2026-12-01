import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// The commands, inside the gate. Each one leaves the renderer, the session and the lifecycle
// as it says, tells the scheduler (`update` and a `.playbackCommand` trigger), and lets
// `command` publish the result.
extension PlaybackCoordinator {
    /// `start` inside the gate: the readers of the three event streams, the remote commands,
    /// the renderer's rate, and the renderer's graph built in the background. Building the
    /// graph is the costliest part of a launch (about 220 ms in the simulator, measured), and
    /// nothing but play needs it, which builds it itself when it is not ready yet
    /// (`startRenderer`): so the launch, and an App Intent that only asks, does not wait
    /// for it (PLAN 8 cold start).
    func performStart() async {
        guard !hasStarted else { return }
        hasStarted = true
        let rendererEvents = await dependencies.renderer.events()
        let schedulerEvents = await dependencies.scheduler.events()
        let textChanges = await dependencies.bookText.changes()
        // Readers for the life of the process; each ends when its stream does.
        Task { [weak self] in
            for await event in rendererEvents { await self?.handleRendererEvent(event) }
        }
        Task { [weak self] in
            for await event in schedulerEvents { await self?.handleSchedulerEvent(event) }
        }
        Task { [weak self] in
            for await change in textChanges { await self?.handleTextChange(change) }
        }
        await dependencies.remoteCommands.configure(Self.remoteCommands(for: preferences.steps))
        await dependencies.renderer.setRate(Self.renderRate)
        let renderer = dependencies.renderer
        track { [weak self] in
            do {
                try await renderer.prepare()
            } catch {
                // Not fatal here: `play` prepares again and reports.
                self?.record(.engineStartFailed, code: Self.rendererError(error).code)
            }
        }
        publishSnapshot()
    }

    // MARK: - Open

    /// Reads everything the new book starts from before it lets go of the open one, so an
    /// open that fails (a book that cannot be read, a listening position that cannot) leaves
    /// playback as it was and writes nothing over a stored position.
    func performOpen(bookID: String, at start: OpenPosition) async throws(PlaybackError) {
        let outline: BookOutline
        do throws(BookTextError) {
            outline = try await dependencies.bookText.outline(bookID: bookID)
        } catch {
            throw .bookUnavailable(error)
        }
        let place = try await startPlace(for: start, in: outline)
        let chapter: PreparedChapter
        do throws(BookTextError) {
            chapter = try await dependencies.bookText.chapter(bookID: bookID, index: place.chapter)
        } catch {
            throw .bookUnavailable(error)
        }
        await cancelFade()
        // Opening never plays (PLAN 7), also when an interruption that stopped the open book
        // ends: an open during it counts as a pause the user asked for.
        switch lifecycle.phase {
        case .playing, .interrupted: await enterPausePath()
        case .idle, .stopped, .pausedReady, .pausedCold: break
        }
        if book != nil {
            submitPositionIfMoved()
            await dropQueue()
        }
        var session = BookSession(outline: outline)
        session.chapters[chapter.index] = chapter
        session.hasListeningPosition = place.isListeningPosition
        book = session
        let sentence = place.offset.flatMap { chapter.sentenceIndex(containing: $0) } ?? 0
        resetPlayback(at: SentencePosition(chapterIndex: chapter.index, sentenceIndex: sentence))
        if start == .resume {
            let resumedAt = book?.storedPosition(of: playhead)
            book?.resumedAt = resumedAt
        }
        isHandedOff = false
        hasEnded = false
        clearWaiting()
        speech.discardAhead()
        speech.nothingToSay = []
        clearRetune()
        notice = nil
        noticeDeadline = nil
        seekGeneration &+= 1
        previousSentenceRequested = false
        stayed.reset(now: now)
        await refreshAudio(chapter: chapter.index)
        _ = lifecycle.handle(.open, now: now, keepReadySeconds: preferences.keepReadySeconds)
        showsNowPlaying = true
        refreshExpectedVoice()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    /// The chapter `start` names and, for a place inside it, the display-text offset (nil:
    /// the chapter's start); and whether that is a listening position (`BookSession
    /// .hasListeningPosition`): every start but a resume with nothing stored.
    private func startPlace(
        for start: OpenPosition, in outline: BookOutline
    ) async throws(PlaybackError) -> (chapter: Int, offset: Int?, isListeningPosition: Bool) {
        guard !outline.chapters.isEmpty else { throw .bookUnavailable(.chapterOutOfRange(0)) }
        let chapters = outline.chapters.indices
        let first = outline.firstChapterToListen(skippingFrontMatter: preferences.skipsFrontMatter) ?? 0
        switch start {
        case .resume:
            guard let stored = try await storedPosition(bookID: outline.bookID) else { return (first, nil, false) }
            let place = Self.resumePlace(of: stored, in: outline) ?? (first, nil)
            return (place.chapter, place.offset, true)
        case .chapterStart:
            let stored = try await storedPosition(bookID: outline.bookID)
            return (stored.flatMap { Self.resumePlace(of: $0, in: outline)?.chapter } ?? first, nil, true)
        case .bookStart:
            return (first, nil, true)
        case .chapter(let index):
            guard chapters.contains(index) else { throw .bookUnavailable(.chapterOutOfRange(index)) }
            return (index, nil, true)
        case .text(let position):
            guard chapters.contains(position.chapterIndex) else {
                throw .bookUnavailable(.chapterOutOfRange(position.chapterIndex))
            }
            return (position.chapterIndex, position.utf16Offset, true)
        }
    }

    /// Where a stored position resumes after the book may have been re-imported (PLAN 4.1:
    /// a position carries the hash of the chapter text it points into): in its chapter when
    /// that still has the text; else in the one chapter that has it now, at the same offset
    /// (a chapter added in front moved it; the position writer may still hold the index from
    /// before); else at the start of its chapter, whose text changed. Nil when its index is
    /// not in the book any more and no chapter has its text.
    static func resumePlace(
        of stored: StoredListeningPosition, in outline: BookOutline
    ) -> (chapter: Int, offset: Int?)? {
        let index = stored.position.chapterIndex
        let indexHolds = outline.chapters.indices.contains(index)
        if indexHolds, outline.chapters[index].textHash == stored.chapterTextHash {
            return (index, stored.position.utf16Offset)
        }
        let same = outline.chapters.filter { $0.textHash == stored.chapterTextHash }
        if same.count == 1 { return (same[0].index, stored.position.utf16Offset) }
        return indexHolds ? (index, nil) : nil
    }

    /// The newest listening position of a book: the one still on its way to the store, or
    /// the stored one; nil when the book has none. A read that fails is
    /// `.bookUnavailable(.storage)`, not "none": the open would start at the book's start
    /// and the next boundary would write that over the position.
    func storedPosition(bookID: String) async throws(PlaybackError) -> StoredListeningPosition? {
        if let latest = positionWriter.latest(bookID: bookID) { return latest }
        do {
            return try await dependencies.positions.position(bookID: bookID)
        } catch {
            throw .bookUnavailable(.storage)
        }
    }

    // MARK: - Play, pause, stop

    func performPlay() async throws(PlaybackError) -> PlayStart {
        guard book != nil else { throw .noBookOpen }
        record(.playRequested)
        await cancelFade()
        guard lifecycle.phase != .playing else { return playStart }
        // Never listened to: playback starts where the reader is (requests-5 decision 38),
        // as the reader's own play does, from any play (the lock screen, the players, Siri).
        // A place that cannot be read (its chapter gone) leaves the playhead where it is.
        if let start = unheardStart(), let target = try? await sentence(at: start, passingOverFrontMatter: false) {
            previousSentenceRequested = false
            await move(to: target, forward: false)
        }
        openTrace(.start)
        if hasEnded {
            hasEnded = false
            assembly = .fresh(at: playhead)
        }
        // A voice installed since, or a list that changed: asked again.
        speech.isUnavailable = false
        _ = try await loadChapter(playhead.chapterIndex)
        traceStage(.chapterReady)
        try await requireAVoice()
        // The ladder (design-2 §2.2): a start buys first, then later; when what is queued was
        // made with other settings than the current ones (a speed, voice or edit change made
        // while paused, requests-6 §3.3: by fingerprint, so a config with the same voice and
        // speed resumes), the paused sentence starts again at the new settings with 20,
        // first, later (§1.6). The planner skips a ladder whose anchor is stored.
        await refreshAudio(chapter: playhead.chapterIndex)
        let retunes = queueHoldsStaleAudio || onDeviceChoiceChangedWhilePaused
        onDeviceChoiceChangedWhilePaused = false
        if retunes {
            await dropQueue()
            resetPlayback(at: playhead)
        }
        ramp = retunes ? .retune(anchor: playhead, cutDone: true) : .start(anchor: playhead)
        // F3 (design-2 §2.6): when the playhead needs cloud audio, the scheduler hears of the
        // play before the session and the engine start, so the request goes out while they
        // do. A play that then fails sends the paused demand after it.
        let asksEarly = await needsCloudAudioAtPlayhead()
        if asksEarly {
            var early = demand
            early.activity = .waitingForNetwork(since: now)
            await send(early, force: true)
            await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true))
        }
        // After a stop Now Playing was cleared; playing shows it again.
        showsNowPlaying = true
        try await perform(.play)
        await resumeAudio()
        await sendDemand(force: true)
        if !asksEarly { await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: true)) }
        return playStart
    }

    /// The reader's place (`setReadingPlace`) when the open book is that one and has no
    /// listening position; else nil.
    private func unheardStart() -> TextPosition? {
        guard let book, !book.hasListeningPosition, let readingPlace, readingPlace.bookID == book.bookID else {
            return nil
        }
        return readingPlace.position
    }

    /// Nothing is queued and the first sentence to say from the playhead on has no audio
    /// yet that cloud audio can still bring (a download Play First plays there needs none).
    private func needsCloudAudioAtPlayhead() async -> Bool {
        guard queue.isEmpty, speech.pending == nil, let source = await sourceAtPlayhead() else { return false }
        guard case .missing = source else { return false }
        if case .unavailable = link.outlook { return false }
        return true
    }

    /// After the renderer started (play, an interruption's end): what was queued before the
    /// pause plays on; with nothing queued, assembly starts at the playhead. What was queued
    /// with settings changed since (design-2 §1.6, by fingerprint) is dropped first: the
    /// paused sentence starts again at the new ones.
    func resumeAudio() async {
        // The chapter's audio as the scheduler has it now: what the settings changed while
        // paused made current.
        await refreshAudio(chapter: playhead.chapterIndex)
        if queueHoldsStaleAudio || onDeviceChoiceChangedWhilePaused {
            onDeviceChoiceChangedWhilePaused = false
            await dropQueue()
            resetPlayback(at: playhead)
            if ramp?.isRetune != true { ramp = .retune(anchor: playhead, cutDone: true) }
        }
        if queue.isEmpty, speech.pending == nil {
            assembly = .fresh(at: playhead)
            await fillQueue()
        } else if queue.contains(where: \.hasStarted) {
            stayed.setAudible(true, now: now)
            await follow()
        }
        await afterFill()
    }

    /// What `play` committed to: the first item queued, a render under way, or the wait.
    var playStart: PlayStart {
        for item in queue {
            switch item.content {
            case .cloud: return .cloudAudio
            case .local: return .onDeviceVoice
            case .titlePause: continue
            }
        }
        if speech.pending != nil || (isHandedOff && !speech.isUnavailable) { return .onDeviceVoice }
        return .waitingForCloud
    }

    /// "No cloud audio can come and no on-device voice is installed" is the play command's
    /// error, not a silent wait (`PlaybackError.noVoiceAvailable`).
    private func requireAVoice() async throws(PlaybackError) {
        guard let source = await sourceAtPlayhead() else { return }
        let cloudCannotCome: Bool
        switch source {
        case .localOnly:
            cloudCannotCome = true
        case .missing(let afterGrace):
            if afterGrace == nil, case .unavailable = link.outlook { cloudCannotCome = true } else { cloudCannotCome = false }
        case .current, .fallback, .skipped:
            cloudCannotCome = false
        }
        guard cloudCannotCome else { return }
        let installed = await dependencies.localVoices.installedVoices()
        let candidates = LocalVoiceSelection.candidates(
            installed: installed, preferredID: preferences.localVoiceID, language: book?.outline.metadata.language,
            excluding: speech.excludedVoices)
        if candidates.isEmpty { throw .noVoiceAvailable }
    }

    /// The Play First source of the first sentence with something to say from the playhead
    /// on, in the playhead's chapter, as a fresh start sees it; nil past its end.
    func sourceAtPlayhead() async -> PlayFirstSource? {
        guard let chapter = await preparedChapter(playhead.chapterIndex) else { return nil }
        let sentences = chapter.sentences(speakingTitle: preferences.speaksChapterTitles)
        var index = playhead.sentenceIndex
        while index < sentences.count, sentences[index].isSkipped { index += 1 }
        guard index < sentences.count, let audio = book?.audio[chapter.index] else {
            return index < sentences.count ? .missing(afterGrace: nil) : nil
        }
        return playFirstSource(forSentence: index, in: audio, previous: .some(nil))
    }

    func performPause() async {
        guard book != nil else { return }
        record(.pauseRequested)
        await cancelFade()
        await enterPausePath()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    func performToggle() async throws(PlaybackError) {
        if lifecycle.phase == .playing {
            await performPause()
        } else {
            _ = try await performPlay()
        }
    }

    func performStop() async {
        guard book != nil else { return }
        record(.stopRequested)
        await cancelFade()
        try? await perform(.stop)
        clearWaiting()
        speech.discardAhead()
        clearRetune()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    func performClose() async {
        guard book != nil else { return }
        record(.stopRequested)
        await cancelFade()
        try? await perform(.closeBook)
        clearWaiting()
        speech.discardAhead()
        speech.nothingToSay = []
        clearRetune()
        sleepTimer = nil
        notice = nil
        noticeDeadline = nil
        book = nil
        isHandedOff = false
        hasEnded = false
        resetPlayback(at: SentencePosition(chapterIndex: 0, sentenceIndex: 0))
        stayed = StayedTime()
        armTimer()
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    // MARK: - Seeking

    /// `SeekUnits` gives a sentence start; audio is entered only where a unit begins (PLAN
    /// 6.4 rule 3), so the seek lands at the start of the unit that holds it, or for a seek
    /// forward at the start of the next unit: a forward seek lands after the sentence
    /// playing. Sentence steps count units: each step goes from the unit the last one
    /// landed on.
    func performSeek(_ request: SeekRequest) async throws(PlaybackError) {
        guard book != nil else { throw .noBookOpen }
        if lifecycle.phase == .playing {
            openTrace(.seek)
            await follow()
        }
        // Time steps are listening time: stored audio is made at the speed, and text not
        // stored is estimated at the pace at the speed (design-2 §1.7).
        let units = SeekUnits(speed: currentSpeed, secondsPerCharacter: audioSecondsPerCharacter())
        let forward = Self.isForward(request)
        let isSentenceStep = request.unit == .sentence && request.amount != 0
        let steps = isSentenceStep ? Int(clamping: request.amount.magnitude) : 1
        let step = isSentenceStep ? SeekRequest(amount: 1, unit: .sentence, direction: forward ? .forward : .backward) : request
        var target = playhead
        var origin = isSentenceStep ? unitStartPosition() : currentTextPosition()
        for index in 0..<steps {
            let result = try await seekResult(for: step, units: units, from: origin)
            var next = try await sentence(at: result.position, passingOverFrontMatter: true)
            // The last step lands in `move`, on the chapter's audio as it is then.
            if index + 1 < steps { next = await landing(for: next, forward: forward) }
            guard next != target || index == 0 else { break }
            target = next
            guard result.boundary == nil, let start = book?.storedPosition(of: next)?.position else { break }
            origin = start
        }
        previousSentenceRequested = Self.isPreviousSentence(request)
        record(.seeked)
        await move(to: target, forward: forward)
    }

    /// A tap ("从这里朗读") is a request to hear that text: front matter included.
    func performSeek(to position: TextPosition) async throws(PlaybackError) {
        guard book != nil else { throw .noBookOpen }
        if lifecycle.phase == .playing { openTrace(.seek) }
        let target = try await sentence(at: position, passingOverFrontMatter: false)
        previousSentenceRequested = false
        record(.seeked)
        await move(to: target, forward: false)
    }

    func performTrack(forward: Bool) async throws(PlaybackError) {
        let direction: SeekDirection = forward ? .forward : .backward
        let request = switch preferences.steps.track {
        case .sentence: SeekRequest(amount: 1, unit: .sentence, direction: direction)
        case .paragraph: SeekRequest(amount: 1, unit: .paragraph, direction: direction)
        case .chapter: SeekRequest(amount: 1, unit: .chapter, direction: direction)
        case .skipStep: preferences.steps.skip.request(direction)
        }
        try await performSeek(request)
    }

    /// What the lock screen's skip buttons say and do (PLAN 6.9, 8): the 后退 / 前进 step
    /// when it is a time, else the 15 s the system shows by default
    /// (`RemoteCommandConfiguration`).
    static func remoteCommands(for steps: StepSettings) -> RemoteCommandConfiguration {
        var configuration = RemoteCommandConfiguration()
        if let seconds = steps.skip.seconds { configuration.skipIntervalSeconds = seconds }
        return configuration
    }

    /// The request moves forward: a positive amount forward, a negative one backward. "The
    /// start of the current sentence" (0) is not.
    static func isForward(_ request: SeekRequest) -> Bool {
        request.amount != 0 && (request.direction == .forward) == (request.amount > 0)
    }

    /// "上一句": the request that also asks for back-fill (PLAN 6.2).
    static func isPreviousSentence(_ request: SeekRequest) -> Bool {
        guard request.unit == .sentence, request.amount.magnitude == 1 else { return false }
        return (request.direction == .backward) == (request.amount > 0)
    }

    /// Seconds as `SeekRequest.amount`: at least one.
    static func wholeSeconds(_ seconds: Double) -> Int {
        guard seconds.isFinite else { return 1 }
        return max(Int(seconds.rounded()), 1)
    }

    /// `SeekUnits` over the prepared chapters, loading each chapter it reaches that is not
    /// loaded yet and asking again.
    private func seekResult(
        for request: SeekRequest, units: SeekUnits, from origin: TextPosition
    ) async throws(PlaybackError) -> SeekResult {
        while true {
            guard let book else { throw .noBookOpen }
            let text = PreparedSeekText(
                outline: book.outline, chapters: book.chapters, audio: book.audio, currentChapter: playhead.chapterIndex,
                skippingFrontMatter: preferences.skipsFrontMatter, speaksTitles: preferences.speaksChapterTitles)
            let result = units.target(for: request, from: origin, in: text)
            guard let missing = text.missingChapter else { return result }
            _ = try await loadChapter(missing)
        }
    }

    /// The sentence that holds `position`. With `passingOverFrontMatter` (a seek by units,
    /// which passes over front matter as continuous playback does, PLAN 6.11), a chapter of
    /// front matter other than the playhead's lands on the next chapter to listen to.
    private func sentence(at position: TextPosition, passingOverFrontMatter: Bool) async throws(PlaybackError) -> SentencePosition {
        guard let outline = book?.outline else { throw .noBookOpen }
        guard outline.chapters.indices.contains(position.chapterIndex) else {
            throw .bookUnavailable(.chapterOutOfRange(position.chapterIndex))
        }
        var chapterIndex = position.chapterIndex
        var offset: Int? = position.utf16Offset
        if passingOverFrontMatter, preferences.skipsFrontMatter, outline.chapters[chapterIndex].isFrontMatter,
           chapterIndex != playhead.chapterIndex,
           let next = outline.chapterToListen(after: chapterIndex, skippingFrontMatter: true) {
            chapterIndex = next
            offset = nil
        }
        let chapter = try await loadChapter(chapterIndex)
        let index = offset.flatMap { chapter.sentenceIndex(containing: $0) } ?? 0
        return SentencePosition(chapterIndex: chapterIndex, sentenceIndex: index)
    }

    /// The playhead as a text position, inside its unit as far as it has been heard: the
    /// time units of `SeekUnits` count from there.
    private func currentTextPosition() -> TextPosition {
        guard let chapter = book?.chapters[playhead.chapterIndex],
              chapter.sentences.indices.contains(playhead.sentenceIndex) else {
            return TextPosition(chapterIndex: playhead.chapterIndex)
        }
        var index = playhead.sentenceIndex
        var heard = playedSecondsInSentence
        let last = min(unitLastSentence, chapter.sentences.count - 1)
        while index < last {
            let duration = sentenceDuration(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: index))
            guard heard >= duration else { break }
            heard -= duration
            index += 1
        }
        let range = chapter.sentences[index].sentence.range
        let duration = sentenceDuration(at: SentencePosition(chapterIndex: playhead.chapterIndex, sentenceIndex: index))
        let fraction = duration > 0 ? min(max(heard / duration, 0), 0.99) : 0
        return TextPosition(chapterIndex: playhead.chapterIndex, utf16Offset: range.lowerBound + Int(Double(range.count) * fraction))
    }

    /// The start of the playhead's unit: sentence steps count from there, so a step back
    /// from inside a unit goes to the unit before it.
    private func unitStartPosition() -> TextPosition {
        book?.storedPosition(of: playhead)?.position ?? TextPosition(chapterIndex: playhead.chapterIndex)
    }

    /// Moves playback to `target` (a seek, a tap, a track step), or where audio can be
    /// entered for it (`landing(for:forward:)`): what was queued is thrown away and assembly
    /// starts there; it plays on if it was playing.
    func move(to target: SentencePosition, forward: Bool) async {
        await cancelFade()
        await dropQueue()
        hasEnded = false
        stallSince = nil
        await refreshAudio(chapter: target.chapterIndex)
        let landing = await landing(for: target, forward: forward)
        if landing.chapterIndex != target.chapterIndex {
            _ = await preparedChapter(landing.chapterIndex)
            await refreshAudio(chapter: landing.chapterIndex)
        }
        resetPlayback(at: landing)
        seekGeneration &+= 1
        stayed.reset(now: now)
        // A seek starts the seek ladder (design-2 §2.2).
        lastRestart = nil
        ramp = .seek(anchor: landing)
        traceStage(.chapterReady)
        submitPosition()
        trimChapters()
        await fillQueue()
        await afterFill()
        await publishNowPlaying(force: true)
        await sendDemand(force: true)
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    // MARK: - Sleep timer, voice, settings

    /// A voice switch (requests-6 decision 52, §3.3). Between cloud configs it is decided
    /// when the scheduler names the config it picked (`noteActiveVoice`): another voice (by
    /// fingerprint) restarts the sentence playing with it and posts the notice; a config
    /// with the same voice and speed changes nothing heard, so nothing restarts, nothing
    /// is said and nothing is bought again. Paused, the next play compares fingerprints.
    /// The on-device voice chosen or given up is heard at once: playing, the sentence
    /// restarts with it; paused, at the next play.
    func performSetVoicePreference(_ preference: VoicePreference) async {
        guard preference != voicePreference else {
            await sendDemand(force: true)
            await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
            return
        }
        let before = noticeContext()
        let onDeviceChanges = (voicePreference == .onDevice) != (preference == .onDevice)
        voicePreference = preference
        if onDeviceChanges {
            pendingVoiceChange = nil
            armTimer()
            stayed.reset(now: now)
            if isPaused { onDeviceChoiceChangedWhilePaused = true }
            await sendDemand(force: true)
            await refreshAudio(chapter: playhead.chapterIndex)
            noticeAfterChange(.voice, before: before)
            await restartAtCurrentSentence(reason: .retune)
        } else {
            pendingVoiceChange = PendingVoiceChange(
                before: before, fingerprint: link.activeVoice, deadline: now + Self.voiceChangeWaitSeconds)
            armTimer()
            await sendDemand(force: true)
        }
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    func performApply(_ newPreferences: ListeningPreferences) async {
        let old = preferences
        let before = noticeContext()
        preferences = newPreferences
        if old.localVoiceID != newPreferences.localVoiceID {
            speech.rendered = [:]
            refreshExpectedVoice()
        }
        // A new speed is a commit, as from `setRate` (requests-6 decision 50): the voice
        // playing restarts its sentence; another voice's speed reaches the scheduler.
        let current = speedVoice
        let changed = Self.changedVoices(from: old.speeds, to: newPreferences.speeds, including: current)
        if !changed.isEmpty {
            let audible = changed.contains(current) && playsCurrentVoice
                && speedSupport.speaks(at: old.speeds.speed(of: current))
                    != speedSupport.speaks(at: newPreferences.speeds.speed(of: current))
            await speedsChanged(changed, audible: audible)
            await sendDemand(force: true)
            await refreshAudio(chapter: playhead.chapterIndex)
            if changed.contains(current) { noticeAfterChange(.speed, before: before) }
        }
        // Play First changed: what is queued is chosen again by the new order.
        if old.playFirstOrder != newPreferences.playFirstOrder {
            await playFirstChanged()
        }
        if hasStarted, Self.remoteCommands(for: old.steps) != Self.remoteCommands(for: newPreferences.steps) {
            await dependencies.remoteCommands.configure(Self.remoteCommands(for: newPreferences.steps))
        }
        if old.localVoiceGrace != newPreferences.localVoiceGrace, waitingSince != nil {
            await evaluateWaiting()
        }
        if old.speaksChapterTitles != newPreferences.speaksChapterTitles
            || old.skipsFrontMatter != newPreferences.skipsFrontMatter {
            await sendDemand(force: true)
        }
    }

    // MARK: - Helpers

    func resetPlayback(at position: SentencePosition) {
        playhead = position
        unitLastSentence = position.sentenceIndex
        playedSecondsInSentence = 0
        assembly = .fresh(at: position)
    }

    /// The voices whose speed differs between `old` and `new`: every config either names,
    /// the on-device voice, and `current` (a config neither names follows the fallback).
    nonisolated static func changedVoices(from old: VoiceSpeeds, to new: VoiceSpeeds, including current: SpeedVoice) -> [SpeedVoice] {
        guard old != new else { return [] }
        var voices: [SpeedVoice] = Set(old.cloud.keys).union(new.cloud.keys).sorted().map { .cloud(configID: $0) }
        voices.append(.onDevice)
        if !voices.contains(current) { voices.append(current) }
        return voices.filter { old.speed(of: $0) != new.speed(of: $0) }
    }

    /// Forgets a restart and a voice switch under way: an open, a stop or a close.
    func clearRetune() {
        lastRestart = nil
        pendingVoiceChange = nil
        onDeviceChoiceChangedWhilePaused = false
        ramp = nil
    }

    func clearWaiting() {
        waitingSince = nil
        graceDeadline = nil
        stallSince = nil
        boundaryDeadline = nil
        armTimer()
    }

    func loadChapter(_ index: Int) async throws(PlaybackError) -> PreparedChapter {
        guard let book else { throw .noBookOpen }
        if let chapter = book.chapters[index] { return chapter }
        do throws(BookTextError) {
            let chapter = try await dependencies.bookText.chapter(bookID: book.bookID, index: index)
            self.book?.chapters[index] = chapter
            return chapter
        } catch {
            throw .bookUnavailable(error)
        }
    }

    /// `loadChapter` for assembly, which treats a chapter it cannot have as the end of what
    /// it can queue.
    func preparedChapter(_ index: Int) async -> PreparedChapter? {
        try? await loadChapter(index)
    }

    /// Asks the scheduler for a chapter's audio as it is now (on open, seek and chapter
    /// crossing; events bring every later change).
    func refreshAudio(chapter: Int) async {
        guard let bookID = book?.bookID else { return }
        if let audio = await dependencies.scheduler.chapterAudio(for: ChapterKey(bookID: bookID, chapterIndex: chapter)) {
            book?.accept(audio)
        }
    }

    /// Keeps only the chapters the playhead, the queue and assembly are in.
    func trimChapters() {
        var kept: Set<Int> = [playhead.chapterIndex, assembly.next.chapterIndex]
        for item in queue { kept.insert(item.chapterIndex) }
        book?.keep(only: kept)
    }

    /// Hands the playhead to the position writer.
    func submitPosition() {
        guard let book, let stored = book.storedPosition(of: playhead) else { return }
        positionWriter.submit(stored, bookID: book.bookID)
        self.book?.hasListeningPosition = true
    }

    /// Hands the playhead to the position writer when it differs from the last one handed
    /// in, or, with none handed in yet, from where the book was opened to resume: the book
    /// another one replaces. A book opened only to resume (at launch, or by the reader while
    /// no book was open) and never played or moved keeps its row as it was, so its date
    /// does not move it up the library's Recently Read (PLAN 10). A book opened elsewhere
    /// (a chapter, a place in the text) has its place written, as before.
    func submitPositionIfMoved() {
        guard let book, let stored = book.storedPosition(of: playhead),
            stored != (positionWriter.latest(bookID: book.bookID) ?? book.resumedAt)
        else { return }
        positionWriter.submit(stored, bookID: book.bookID)
    }
}
