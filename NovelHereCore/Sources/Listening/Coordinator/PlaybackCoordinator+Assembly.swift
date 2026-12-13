import AudioCodec
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Assembling render items from the playhead on (PLAN 6.4, 6.7 hand-off, 6.9, 6.11).
extension PlaybackCoordinator {
    /// A stored or arriving piece that serves a sentence, as `ChapterAudio.source` names it.
    struct CloudCandidate {
        var layout: PieceLayout
        var entryIndex: Int
        var runSentences: [Int]
        var arriving: ArrivingPiece?
    }

    enum LocalStep {
        case queued
        case rendering
        /// One on-device sentence already waits in the renderer.
        case full
        case noVoice
    }

    /// Queues items from `assembly.next` until `JoinPolicy.itemsQueuedAhead` wait behind the
    /// one playing, or until something stops it (`fillOutcome` says what). Runs while
    /// playing and while paused within the grace window, so that a resume is instant.
    ///
    /// Paused, with no command of the listener's under way, it queues only from chapters
    /// that are held: nobody waits to hear a chapter read ahead of a resume, and a chapter
    /// has no time limit (decision 121), so that read would go on, for a rule that does not
    /// end, for as long as the pause. The play that follows reads the chapter, and is waited
    /// for.
    func fillQueue() async {
        guard let outline = book?.outline, !hasEnded,
              lifecycle.phase == .playing || lifecycle.phase.isPausedReady else {
            fillOutcome = .notPlaying
            return
        }
        // Behind an item whose piece was not kept nothing is queued: where playback goes on
        // is known when it ends (`itemEnded`).
        guard !queue.contains(where: \.lostItsPiece) else {
            fillOutcome = .queueFull
            return
        }
        while true {
            guard queue.lazy.filter({ !$0.hasStarted }).count < JoinPolicy.itemsQueuedAhead else {
                fillOutcome = .queueFull
                return
            }
            if assembly.titlePauseDue {
                await queueTitlePause()
                continue
            }
            guard book?.chapters[assembly.next.chapterIndex] != nil || listenerWaitsForChapters else {
                fillOutcome = .notPlaying
                return
            }
            // The chapter first: reading it may place assembly (`loadChapter`, decision 121).
            let chapter: PreparedChapter
            do {
                chapter = try await loadChapter(assembly.next.chapterIndex)
            } catch {
                fillOutcome = .textUnavailable(error)
                return
            }
            let position = assembly.next
            guard position.sentenceIndex < chapter.sentences.count else {
                if sleepTimer?.chapterEndsLeft == 1 {
                    fillOutcome = .chapterEndForSleep
                    return
                }
                guard let next = outline.chapterToListen(after: chapter.index, skippingFrontMatter: preferences.skipsFrontMatter)
                else {
                    fillOutcome = .bookEnd
                    return
                }
                assembly = .fresh(at: SentencePosition(chapterIndex: next, sentenceIndex: 0))
                await refreshAudio(chapter: next)
                continue
            }
            let sentence = chapter.sentences[position.sentenceIndex]
            if chapter.isSkipped(position.sentenceIndex, speakingTitle: preferences.speaksChapterTitles)
                || speech.nothingToSay.contains(position) {
                assembly.next.sentenceIndex += 1
                continue
            }
            let audio = book?.audio[chapter.index]
            switch audio.map({ playFirstSource(forSentence: position.sentenceIndex, in: $0) }) ?? .missing(afterGrace: nil) {
            case .skipped:
                assembly.next.sentenceIndex += 1
                continue
            case .current:
                var entered = CloudQueueing.gone
                if let audio { entered = await queueCloud(at: position, in: audio) }
                if entered == .queued { continue }
                // Current audio that can't be entered here behind a lower source: a fallback
                // ranked below Current covering the sentence goes on (no wait), else the
                // on-device voice, at once: stored audio the rule keeps out, or a piece still
                // arriving with no entry confirmed here, is not waited for (the hand-back rule);
                // the cloud voice comes back at the next piece start or detected pause.
                if let audio, assembly.followsLowerSource, let lower = lowerPlacement(position.sentenceIndex, in: audio),
                   await queueCloud(at: position, in: audio, fallback: lower) == .queued { continue }
                guard isHandedOff || entered == .notEnterableHere else {
                    fillOutcome = .missing
                    return
                }
            case .fallback(let placement):
                var entered = CloudQueueing.gone
                if let audio { entered = await queueCloud(at: position, in: audio, fallback: placement) }
                if entered == .queued { continue }
                // A fallback's audio that can't be entered here: the on-device voice says the
                // sentence at once. Nothing is bought from the cloud for what a fallback Play
                // First plays covers, so a wait for it would never end.
                guard isHandedOff || entered == .notEnterableHere else {
                    fillOutcome = .missing
                    return
                }
            case .localOnly:
                break
            case .missing(let afterGrace):
                // Nothing will come from the cloud: the on-device voice speaks at once.
                if case .unavailable = link.outlook { isHandedOff = true }
                // After the grace a fallback ranked below Current covering the sentence
                // plays before the on-device voice (C6).
                if isHandedOff, let afterGrace, let audio,
                   await queueCloud(at: position, in: audio, fallback: afterGrace) == .queued {
                    continue
                }
                guard isHandedOff else {
                    fillOutcome = .missing
                    return
                }
            }
            switch await speakLocally(position, sentence: sentence) {
            case .queued:
                continue
            case .rendering:
                fillOutcome = .localPending
                return
            case .full:
                fillOutcome = .queueFull
                return
            case .noVoice:
                fillOutcome = .missing
                return
            }
        }
    }

    /// What follows assembly while playing with nothing left to play: the wait for the
    /// cloud, the end of the book, the sleep timer's chapter end.
    func afterFill() async {
        guard lifecycle.phase == .playing else { return }
        guard queue.isEmpty, speech.pending == nil else {
            if !queue.isEmpty {
                waitingSince = nil
                graceDeadline = nil
                armTimer()
            }
            return
        }
        switch fillOutcome {
        case .missing:
            await beginWaiting()
        case .textUnavailable(let error):
            // Not an error when the chapter's read gave way to the listener's own command
            // (`keepError`): that command says what happens next.
            keepError(error)
            await enterPausePath()
        case .bookEnd:
            await beginEndOfBook()
        case .chapterEndForSleep:
            await fireSleepTimerAtChapterEnd()
        case .notPlaying, .queueFull, .localPending:
            break
        }
    }

    // MARK: - Play First

    /// Where assembly takes sentence `index` from (requests-6 decision 51,
    /// `ChapterAudio.source(forSentence:order:cloudCanPlay:previous:)`): the Play First
    /// order, whether the cloud can play now, and what played the sentence before
    /// (`previous`, by default what assembly follows).
    func playFirstSource(
        forSentence index: Int, in audio: ChapterAudio, previous: PlayedSource?? = nil
    ) -> PlayFirstSource {
        audio.source(
            forSentence: index, order: preferences.playFirstOrder, cloudCanPlay: cloudCanPlay,
            previous: previous ?? assembly.playedSource, onDeviceVoiceChosen: voicePreference == .onDevice)
    }

    /// The fallback ranked below Current that Play First would play sentence `index` from
    /// when Current can't, ranked against the current voice at its speed; nil when none
    /// covers it.
    func lowerPlacement(_ index: Int, in audio: ChapterAudio) -> FallbackPlacement? {
        audio.lowerPlacement(
            forSentence: index, order: preferences.playFirstOrder, preferredVoice: audio.currentFingerprint)
    }

    /// What decides Play First changed (the order in `apply`, or whether the cloud can
    /// play): what is queued is chosen again by it, and assembly goes on.
    func playFirstChanged() async {
        guard book != nil else { return }
        for chapter in Set(queue.map(\.chapterIndex) + [assembly.next.chapterIndex]).sorted() {
            if let audio = book?.audio[chapter] { await revalidateQueue(in: audio) }
        }
        await fillQueue()
        await afterFill()
    }

    /// Whether current audio can come from the cloud now (`CloudPlayability`, from the
    /// scheduler's link: its path, a failed check in `degraded`, a rate-limit wait longer
    /// than the audio stored ahead, every config out, no usable config).
    var cloudCanPlay: Bool {
        link.cloudCanPlay()
    }

    // MARK: - Cloud items

    /// A fallback's piece for `sentence` (Play First: a download or the Short-term Buffer),
    /// as a layout and a run; nil when the placement no longer names a stored piece of
    /// `audio`.
    func fallbackCandidate(_ placement: FallbackPlacement, for sentence: Int, in audio: ChapterAudio) -> CloudCandidate? {
        guard audio.fallbacks.indices.contains(placement.fallbackIndex) else { return nil }
        let fallback = audio.fallbacks[placement.fallbackIndex]
        guard let piece = fallback.coverage.pieces.first(where: { $0.id == placement.location.pieceID }) else { return nil }
        return CloudCandidate(
            layout: PieceLayout(stored: piece, fallback: fallback), entryIndex: placement.location.entryIndex,
            runSentences: CloudItemPlanner.spokenRun(from: sentence, count: placement.location.runLength, in: audio.sentences),
            arriving: nil)
    }

    /// The piece `ChapterAudio.source` names for `sentence`, as a layout and a run; nil when
    /// the source is not cloud audio.
    func cloudCandidate(for sentence: Int, in audio: ChapterAudio) -> CloudCandidate? {
        switch audio.source(forSentence: sentence) {
        case .stored(let voiceIndex, let location):
            guard audio.voices.indices.contains(voiceIndex),
                  let piece = audio.voices[voiceIndex].coverage.pieces.first(where: { $0.id == location.pieceID })
            else { return nil }
            return CloudCandidate(
                layout: PieceLayout(
                    stored: piece, configID: audio.voices[voiceIndex].configID,
                    entryDurations: audio.voices[voiceIndex].coverage.entryDurations(ofPiece: piece.id)),
                entryIndex: location.entryIndex,
                runSentences: CloudItemPlanner.spokenRun(from: sentence, count: location.runLength, in: audio.sentences),
                arriving: nil)
        case .arriving(let arrivingIndex, let entryIndex):
            guard audio.arriving.indices.contains(arrivingIndex) else { return nil }
            let piece = audio.arriving[arrivingIndex]
            return CloudCandidate(
                layout: PieceLayout(arriving: piece, sentences: audio.sentences), entryIndex: entryIndex,
                runSentences: Array(piece.spokenSentences[entryIndex...]), arriving: piece)
        case .skipped, .localOnly, .missing:
            return nil
        }
    }

    func planInput(
        for candidate: CloudCandidate, in audio: ChapterAudio, record: PieceRecord?, entry: CloudItemPlanner.Entry,
        followsCloudPiece: Bool = false
    ) -> CloudItemPlanner.Input {
        CloudItemPlanner.Input(
            sentences: audio.sentences, layout: candidate.layout, entryIndex: candidate.entryIndex,
            runSentences: candidate.runSentences, speechStart: record?.speechStart, speechEnd: record?.speechEnd,
            entry: entry, followsCloudPiece: followsCloudPiece,
            lastTitleSentence: book?.lastTitleSentence(
                ofChapter: audio.chapter.chapterIndex, speaksTitles: preferences.speaksChapterTitles))
    }

    /// Where an item of `candidate` may begin behind what `cursor` follows
    /// (`CloudItemPlanner.Entry`):
    /// - at a fresh start, at the start of its sentence's unit;
    /// - after the on-device voice, or after the wait of a hand-off (`isHandedOff`, the
    ///   first item after it included), only at its piece's start or a detected pause: the
    ///   hand-back rule (decision 83, PLAN 6.7 hand-off steps 3 and 4);
    /// - taking over from another source (current audio after a fallback's, a fallback's
    ///   after anything), at an entry point, never backing up into what was heard;
    /// - current audio after current audio, at the start of its unit.
    /// A title pause in between changes none of this (`AssemblyCursor.lastSource`).
    func entry(for candidate: CloudCandidate, after cursor: AssemblyCursor) -> CloudItemPlanner.Entry {
        if cursor.isFreshStart { return .unitStart }
        if isHandedOff || cursor.lastSource == .local { return .detectedPause }
        if cursor.followsLowerSource || candidate.layout.isFallback { return .entryPoint }
        return .unitStart
    }

    /// Whether the cloud voice can take over at `sentence` from what `cursor` follows (the
    /// on-device voice, a fallback): stored or arriving cloud audio there that
    /// `entry(for:after:)` lets it begin at.
    func cloudCanTakeOver(at sentence: Int, in audio: ChapterAudio, after cursor: AssemblyCursor) -> Bool {
        guard let candidate = cloudCandidate(for: sentence, in: audio) else { return false }
        return CloudItemPlanner.plan(
            planInput(for: candidate, in: audio, record: nil, entry: entry(for: candidate, after: cursor))) != nil
    }

    /// Whether `placement`'s fallback can take over at `sentence` from what `cursor`
    /// follows: its audio there, where `entry(for:after:)` lets it begin.
    func fallbackCanTakeOver(
        _ placement: FallbackPlacement, at sentence: Int, in audio: ChapterAudio, after cursor: AssemblyCursor
    ) -> Bool {
        guard let candidate = fallbackCandidate(placement, for: sentence, in: audio) else { return false }
        return CloudItemPlanner.plan(
            planInput(for: candidate, in: audio, record: nil, entry: entry(for: candidate, after: cursor))) != nil
    }

    /// What `queueCloud` did.
    enum CloudQueueing: Equatable {
        case queued
        /// The audio is there, but may not begin at the sentence behind what assembly
        /// follows (`entry(for:after:)`): another source says the sentence.
        case notEnterableHere
        /// No piece serves the sentence any more (gone since the scheduler said so).
        case gone
        /// A response still arriving serves the sentence, and its stream has not reached it
        /// yet (`CloudItemPlanner.awaitsArrival`): playback waits for it, as for any audio
        /// on its way.
        case awaitingArrival
    }

    /// Queues the cloud item for `position`, from current audio or from `fallback`.
    func queueCloud(
        at position: SentencePosition, in audio: ChapterAudio, fallback: FallbackPlacement? = nil
    ) async -> CloudQueueing {
        let found = fallback.map { fallbackCandidate($0, for: position.sentenceIndex, in: audio) }
            ?? cloudCandidate(for: position.sentenceIndex, in: audio)
        guard let candidate = found else { return .gone }
        let record = await dependencies.pieces.record(of: candidate.layout.pieceID)
        let input = planInput(
            for: candidate, in: audio, record: record, entry: entry(for: candidate, after: assembly),
            followsCloudPiece: assembly.followsCloudPiece)
        if CloudItemPlanner.awaitsArrival(input) { return .awaitingArrival }
        guard let plan = CloudItemPlanner.plan(input), let last = plan.sentences.last else { return .notEnterableHere }
        let bytes: any PieceByteSource
        if let arriving = candidate.arriving {
            bytes = arriving.bytes
        } else {
            do throws(PieceReadError) {
                bytes = try await dependencies.pieces.bytes(for: candidate.layout.pieceID)
            } catch {
                // Evicted or removed since the scheduler said so: ask what is there now; the
                // next fill uses it.
                await refreshAudio(chapter: position.chapterIndex)
                return .gone
            }
        }
        let id = RenderItemID()
        await dependencies.renderer.enqueue(RenderItem(
            id: id, source: MP3PCMSource(bytes: bytes, startSample: plan.startSample), endSample: plan.endSample,
            fadeInSamples: plan.fadeInSamples))
        let run = CloudRun(
            chapterIndex: position.chapterIndex, requestedSentence: position.sentenceIndex, layout: candidate.layout,
            plan: plan, speechLevelDBFS: record?.speechLevelDBFS)
        queue.append(QueuedItem(id: id, content: .cloud(run), lastSourceBefore: assembly.lastSource))
        traceStage(.itemQueued)
        assembly = AssemblyCursor(
            next: SentencePosition(chapterIndex: position.chapterIndex, sentenceIndex: last + 1),
            titlePauseDue: plan.endsTitle, previous: AssemblyCursor.previous(fallback: candidate.layout.fallback))
        isHandedOff = false
        return .queued
    }

    // MARK: - The title pause

    private func queueTitlePause() async {
        let id = RenderItemID()
        let silence = [Float](repeating: 0, count: CanonicalAudio.sampleCount(forSeconds: JoinPolicy.titlePauseSeconds))
        await dependencies.renderer.enqueue(RenderItem(id: id, source: InMemoryPCMSource(PCMChunk(samples: silence))))
        queue.append(QueuedItem(
            id: id, content: .titlePause(TitlePause(next: assembly.next)), lastSourceBefore: assembly.lastSource))
        assembly.titlePauseDue = false
        // Nothing is joined across the pause; what spoke before it stays `lastSource`.
        assembly.previous = .none
    }

    // MARK: - The on-device voice

    /// Queues the rendered sentence when no other on-device sentence waits in the renderer
    /// (hand-off step 2), and renders it ahead when it is not rendered yet.
    private func speakLocally(_ position: SentencePosition, sentence: TTSSentence) async -> LocalStep {
        guard !speech.isUnavailable else { return .noVoice }
        let oneWaits = queue.contains { !$0.hasStarted && $0.isLocal }
        let rate = localRate
        if let rendered = speech.rendered[position], rendered.ttsText == sentence.ttsText, rendered.rate == rate {
            guard !oneWaits else { return .full }
            speech.rendered[position] = nil
            await queueLocal(rendered, at: position)
            return .queued
        }
        // Rendered ahead or under way at another speed: made again at this one (design-2 §1.9).
        if speech.pending?.position != position || speech.pending?.rate != rate { startRender(sentence.ttsText, at: position) }
        return oneWaits ? .full : .rendering
    }

    private func queueLocal(_ rendered: LocalSpeechState.Rendered, at position: SentencePosition) async {
        let id = RenderItemID()
        let gain = SpeechLevelMeter.gain(from: rendered.levelDBFS, to: await cloudLevelDBFS(near: position))
        await dependencies.renderer.enqueue(RenderItem(id: id, source: InMemoryPCMSource(rendered.chunk), gain: gain))
        queue.append(QueuedItem(
            id: id,
            content: .local(LocalItem(
                position: position, voice: rendered.voice, duration: rendered.chunk.duration, rate: rendered.rate)),
            lastSourceBefore: assembly.lastSource))
        traceStage(.itemQueued)
        assembly = AssemblyCursor(
            next: SentencePosition(chapterIndex: position.chapterIndex, sentenceIndex: position.sentenceIndex + 1),
            titlePauseDue: book?.lastTitleSentence(
                ofChapter: position.chapterIndex, speaksTitles: preferences.speaksChapterTitles) == position.sentenceIndex,
            previous: .local)
    }

    /// The level the on-device voice is matched to (PLAN 6.7 hand-off step 5): the last
    /// cloud piece heard, which a piece still arriving then has once it is stored. Before
    /// any was heard in this process (a cold start into a hole, no network), the cloud
    /// voice's stored piece nearest to `position` in its chapter, which is what plays when
    /// the cloud voice takes over; it then stands for the cloud level until one is heard.
    private func cloudLevelDBFS(near position: SentencePosition) async -> Double? {
        if let last = lastCloudLevel {
            if let level = last.levelDBFS { return level }
            if let level = await dependencies.pieces.record(of: last.pieceID)?.speechLevelDBFS {
                lastCloudLevel?.levelDBFS = level
                return level
            }
        }
        guard let audio = book?.audio[position.chapterIndex], let voice = audio.voices.first,
              audio.sentences.indices.contains(position.sentenceIndex) else { return nil }
        // Pieces record stored ranges (decision 121).
        let range = audio.sentences[position.sentenceIndex].storedRange
        let nearest = voice.coverage.pieces.sorted { Self.distance(of: $0, to: range) < Self.distance(of: $1, to: range) }
        for piece in nearest.prefix(Self.storedLevelCandidates) {
            if let level = await dependencies.pieces.record(of: piece.id)?.speechLevelDBFS {
                lastCloudLevel = CloudLevel(pieceID: piece.id, levelDBFS: level)
                return level
            }
        }
        return nil
    }

    /// Stored pieces whose rows are read for a level before giving up (a row without one
    /// is a piece nothing in which was above the silence threshold).
    private static let storedLevelCandidates = 3

    /// How far the piece's text is from `range`, in UTF-16 units: 0 when they overlap; at the
    /// same distance a piece ahead comes before one behind.
    private static func distance(of piece: StoredPiece, to range: Range<Int>) -> Int {
        if range.upperBound <= piece.utf16Range.lowerBound { return 2 * (piece.utf16Range.lowerBound - range.upperBound) }
        if piece.utf16Range.upperBound <= range.lowerBound { return 2 * (range.lowerBound - piece.utf16Range.upperBound) + 1 }
        return 0
    }

    private func startRender(_ text: String, at position: SentencePosition) {
        speech.pending?.task.cancel()
        let provider = dependencies.localVoices
        let installed = speech.installedVoices
        let preferredID = preferences.localVoiceID
        let language = book?.outline.metadata.language
        let excluded = speech.excludedVoices
        let rate = localRate
        let task = track { [weak self] in
            let result = await LocalSpeech.render(
                text, provider: provider, installed: installed, preferredID: preferredID, language: language,
                excluding: excluded, rate: rate)
            await self?.renderFinished(result, text: text, at: position, rate: rate)
        }
        speech.pending = LocalSpeechState.Pending(position: position, task: task, rate: rate)
    }

    private func renderFinished(
        _ result: LocalSpeech.Result, text: String, at position: SentencePosition, rate: Double
    ) async {
        await gate.run {
            self.speech.excludedVoices.formUnion(result.failedVoices)
            if let listed = result.listedVoices { self.speech.installedVoices = listed }
            // A seek, a reset or a hand-off that replaced the queue, or a render for another
            // sentence, canceled this one: what it brings back is dropped, also when the
            // voice finished before it noticed.
            guard !Task.isCancelled else { return }
            self.speech.pending = nil
            switch result.outcome {
            case .rendered(let chunk, let voice, let level):
                self.speech.rendered[position] = LocalSpeechState.Rendered(
                    ttsText: text, chunk: chunk, voice: voice, levelDBFS: level, rate: rate)
                self.speech.measure(chunk, characters: text.count, rate: rate)
            case .nothingToSay:
                self.speech.nothingToSay.insert(position)
            case .noVoice:
                self.speech.isUnavailable = true
            case .canceled:
                return
            }
            await self.fillQueue()
            await self.afterFill()
            await self.refreshOutputs()
        }
    }
}
