import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// What playback is told about audio (`ChapterAudio` with its Play First fallbacks,
// `BufferLevel`), and retention.
extension SynthesisScheduler {
    /// `ChapterAudio` of one chapter as it is now; nil when the book or chapter is unknown
    /// or its stored audio cannot be read. Its revision is taken before anything is read,
    /// so a snapshot begun after a change always outranks one begun before it, whichever
    /// finishes loading first (the coordinator keeps the highest). The pieces arriving are
    /// taken with it, before the stored ones are read: a piece is stored before its flight
    /// goes, so one stored while the snapshot loads is still listed as arriving, never in
    /// neither list, which playback takes for a piece nothing of was kept (decision 81).
    /// The next snapshot, which outranks this one, lists it stored.
    func chapterAudioSnapshot(_ chapter: ChapterKey) async -> ChapterAudio? {
        chapterAudioRevision += 1
        let revision = chapterAudioRevision
        let voices = playbackVoices
        let inFlight = flights.values.filter { $0.chapter == chapter && $0.isArriving }
        guard let loaded = await loadChapter(chapter, voices: voices) else { return nil }
        let view = view(of: loaded, voices: voices)
        // A flight planned on another split of the chapter (a text replacement changed since,
        // decision 121) is not announced: its indices name other sentences now.
        let arriving = inFlight
            .compactMap { $0.arriving(in: view.sentences) }
            .sorted { $0.sentenceRange.lowerBound < $1.sentenceRange.lowerBound }
        // The buffer's and the downloads' coverage (decision 51 Play First): the coordinator
        // decides with it.
        let fallbacks = await fallbacks(for: chapter, sentences: view.sentences, current: view.voices.first?.fingerprint)
        return ChapterAudio(
            chapter: chapter, sentences: view.sentences,
            voices: view.voices.indices.map { index in
                let voice = view.voices[index]
                return VoiceCoverage(
                    configID: voice.configID, fingerprint: voice.fingerprint, coverage: voice.coverage,
                    servesOnly: view.servesOnly(forVoiceAt: index))
            },
            arriving: arriving, localOnly: Array(view.localOnly.ranges), revision: revision,
            fallbacks: fallbacks)
    }

    func publishAudio(_ chapter: ChapterKey) async {
        guard let audio = await chapterAudioSnapshot(chapter) else { return }
        hub.yield(.audio(audio))
        if let traced = trace.open?.flight, let flight = flights[traced], flight.chapter == chapter, flight.isArriving,
           audio.arriving.contains(where: { $0.pieceID == flight.sink?.pieceID }) {
            recordTrace(.arrivingAnnounced, flight: traced)
        }
    }

    /// Sends `ChapterAudio` for the chapters of a pass that were not announced since the
    /// book, the title setting or the voice order changed. True when it sent any.
    func announce(_ chain: [LoadedChapter]) async -> Bool {
        let fresh = chain.map(\.key).filter { !announcedChapters.contains($0) }
        for chapter in fresh {
            announcedChapters.insert(chapter)
            await publishAudio(chapter)
        }
        return !fresh.isEmpty
    }

    /// A new voice order (another config in use, a config added or removed) changes what
    /// playback plays every chapter from.
    func noteVoiceOrder() {
        let order = playbackVoices.map(\.fingerprint)
        guard order != lastVoiceOrder else { return }
        lastVoiceOrder = order
        announcedChapters = []
    }

    /// Sends `.buffer` when stored or planned audio moved by a second or more, or the
    /// target or the setting changed.
    func publishBuffer(_ level: BufferLevel) {
        let moved = abs(level.storedAheadSeconds - lastBuffer.storedAheadSeconds) >= 1
            || abs(level.plannedAheadSeconds - lastBuffer.plannedAheadSeconds) >= 1
        guard moved || level.targetAheadSeconds != lastBuffer.targetAheadSeconds
            || level.settingAheadSeconds != lastBuffer.settingAheadSeconds else { return }
        lastBuffer = level
        hub.yield(.buffer(level))
    }

    /// What retention counts as current (design-2 §1.8, C3): the fingerprints of every
    /// usable config at its own speed (requests-6 §3.2: more than playback's Current, so
    /// another configured voice's audio is not evicted first). Audio of every other
    /// fingerprint gets no resume reserve and no ahead spare and goes first under the size
    /// cap.
    func retentionFingerprints() -> Set<VoiceFingerprint> {
        roster.fingerprints
    }

    /// PLAN 6.3 after pieces were stored, at most once a minute: the behind setting, the
    /// size cap, the resume reserve of every recent book (the playing one from its playhead).
    /// What downloads hold is exempt (design-3 §7.2).
    func applyRetentionIfDue() async {
        let now = self.now
        if let last = lastRetentionAt, now - last < SchedulerTuning.retentionIntervalSeconds { return }
        lastRetentionAt = now
        var positions = resumePositions
        if let bookID = demand.bookID {
            let chapter = ChapterKey(bookID: bookID, chapterIndex: demand.playhead.chapterIndex)
            let sentences = plans.sentences[ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles)]
            if let sentences, sentences.indices.contains(demand.playhead.sentenceIndex) {
                positions[bookID] = TextPosition(
                    chapterIndex: chapter.chapterIndex,
                    // Stored, as the resume positions and the pieces are (decision 121).
                    utf16Offset: sentences[demand.playhead.sentenceIndex].storedRange.lowerBound)
            }
        }
        let fingerprint = activeConfigID.flatMap(roster.usable)?.fingerprint ?? roster.usable.first?.fingerprint
        let policy = fingerprint.map { policy(for: $0) } ?? BufferPolicy(settings: settings.buffer)
        guard let evicted = try? await dependencies.audioStore.applyRetention(
            policy, resumePositions: positions, playingBookID: demand.bookID,
            currentFingerprints: retentionFingerprints(), holds: allDownloadHolds), !evicted.pieceIDs.isEmpty else { return }
        audioChanged(inBook: nil)
        announcedChapters = []
    }

    // MARK: - Play First's fallbacks (requests-6 decision 51)

    /// The fallback coverage of a chapter (`ChapterAudio.fallbacks`, design-3 §7.3 as
    /// adapted by C2 and requests-6 decision 51): one entry per download and voice that
    /// holds stored audio here, built from the pieces its hold holds; then one Short-term
    /// Buffer entry per other stored fingerprint of the chapter than `current` (the current
    /// voice at its speed), built from the pieces no download holds. Kept per chapter and
    /// current fingerprint until that chapter's audio changes (`audioChanged(in:)`); at
    /// most two reads of the store otherwise.
    func fallbacks(
        for chapter: ChapterKey, sentences: [TTSSentence], current: VoiceFingerprint?
    ) async -> [SourcedCoverage] {
        let key = FallbackKey(
            text: ChapterPlans.TextKey(chapter: chapter, speaksTitle: demand.speaksChapterTitles), current: current)
        if let kept = fallbackCache[key] {
            useFallbacks(key)
            return kept
        }
        let revision = audioRevision
        let store = dependencies.audioStore
        guard let stored = try? await store.storedFingerprints(bookID: chapter.bookID, chapterIndex: chapter.chapterIndex)
        else { return [] }
        let present = Set(stored)
        let sources = downloadSources.filter { Self.hold($0.hold, overlaps: chapter) }
        // The fingerprints some entry is built from: the download voices that have audio
        // here, and every stored one but the current voice.
        var wanted = stored.filter { $0 != current }
        for voice in sources.flatMap(\.voices) where present.contains(voice.fingerprint) && !wanted.contains(voice.fingerprint) {
            wanted.append(voice.fingerprint)
        }
        var audio: [VoiceFingerprint: StoredVoiceAudio] = [:]
        if !wanted.isEmpty {
            guard let read = try? await store.storedAudio(
                bookID: chapter.bookID, chapterIndex: chapter.chapterIndex, fingerprints: wanted, sentences: sentences)
            else { return [] }
            audio = read
        }
        var result: [SourcedCoverage] = []
        for source in sources {
            var seen: Set<VoiceFingerprint> = []
            for voice in source.voices where seen.insert(voice.fingerprint).inserted {
                guard let coverage = audio[voice.fingerprint]?.coverage else { continue }
                let held = coverage.pieces.filter { source.hold.holds($0) }
                guard !held.isEmpty else { continue }
                result.append(SourcedCoverage(
                    origin: .download(source.id), configID: voice.configID, fingerprint: voice.fingerprint,
                    voiceName: voice.displayName, speed: Self.speed(of: voice.fingerprint), madeAt: source.madeAt,
                    coverage: CoverageMap(
                        chapterIndex: chapter.chapterIndex, fingerprint: voice.fingerprint, sentences: sentences,
                        pieces: held)))
            }
        }
        // The Short-term Buffer: other voices and speeds, what no download holds.
        let holds = sources.map(\.hold)
        for fingerprint in stored where fingerprint != current {
            guard let coverage = audio[fingerprint]?.coverage else { continue }
            let free = coverage.pieces.filter { piece in !holds.contains { $0.holds(piece) } }
            guard let newest = free.map(\.createdAt).max() else { continue }
            let config = roster.all.first {
                $0.voice?.fingerprint.serviceFamily == fingerprint.serviceFamily && $0.voice?.voice == fingerprint.voice
            }
            let name = config.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? fingerprint.voice
            result.append(SourcedCoverage(
                origin: .buffer, configID: config?.id ?? "", fingerprint: fingerprint, voiceName: name,
                speed: Self.speed(of: fingerprint), madeAt: newest,
                coverage: CoverageMap(
                    chapterIndex: chapter.chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: free)))
        }
        if revision == audioRevision {
            fallbackCache[key] = result
            useFallbacks(key)
        }
        return result
    }

    /// Marks the fallbacks of `key` used, and drops those used longest ago beyond
    /// `ChapterPlans.capacity`.
    private func useFallbacks(_ key: FallbackKey) {
        if let dropped = fallbackUses.use(key) { fallbackCache[dropped] = nil }
    }

    /// Drops the fallbacks `shouldForget` names, every one by default.
    func forgetFallbacks(where shouldForget: (FallbackKey) -> Bool = { _ in true }) {
        fallbackCache = fallbackCache.filter { !shouldForget($0.key) }
        fallbackUses.forget(where: shouldForget)
    }

    /// Sentences some fallback covers in a chapter: what playback leaves unbought when that
    /// source ranks above Current.
    static func covered(by fallbacks: [SourcedCoverage], sentences: [TTSSentence]) -> RangeSet<Int> {
        var result = RangeSet<Int>()
        for index in sentences.indices where fallbacks.contains(where: { $0.coverage.isCovered(index) }) {
            result.insert(contentsOf: index..<index + 1)
        }
        return result
    }

    /// The hold's range reaches into the chapter.
    static func hold(_ hold: DownloadHold, overlaps chapter: ChapterKey) -> Bool {
        guard hold.bookID == chapter.bookID, hold.start.chapterIndex <= chapter.chapterIndex else { return false }
        return hold.end > TextPosition(chapterIndex: chapter.chapterIndex, utf16Offset: 0)
    }
}
