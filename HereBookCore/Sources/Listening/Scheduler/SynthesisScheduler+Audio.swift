import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// What playback is told about audio (`ChapterAudio`, `BufferLevel`), and retention.
extension SynthesisScheduler {
    /// `ChapterAudio` of one chapter as it is now; nil when the book or chapter is unknown
    /// or its stored audio cannot be read.
    func chapterAudioSnapshot(_ chapter: ChapterKey) async -> ChapterAudio? {
        let voices = playbackVoices
        guard let loaded = await loadChapter(chapter, voices: voices) else { return nil }
        let view = view(of: loaded, voices: voices)
        chapterAudioRevision += 1
        let arriving = flights.values
            .filter { $0.chapter == chapter }
            .compactMap(\.arriving)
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
            arriving: arriving, localOnly: Array(view.localOnly.ranges), revision: chapterAudioRevision,
            fallbacks: fallbacks)
    }

    func publishAudio(_ chapter: ChapterKey) async {
        guard let audio = await chapterAudioSnapshot(chapter) else { return }
        hub.yield(.audio(audio))
        if let traced = trace.open?.flight, let flight = flights[traced], flight.chapter == chapter, flight.isArriving {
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
                    utf16Offset: sentences[demand.playhead.sentenceIndex].sentence.range.lowerBound)
            }
        }
        let fingerprint = activeConfigID.flatMap(roster.usable)?.fingerprint ?? roster.usable.first?.fingerprint
        let policy = fingerprint.map { policy(for: $0) } ?? BufferPolicy(settings: settings.buffer)
        guard let evicted = try? await dependencies.audioStore.applyRetention(
            policy, resumePositions: positions, playingBookID: demand.bookID,
            currentFingerprints: retentionFingerprints(), holds: allDownloadHolds), !evicted.pieceIDs.isEmpty else { return }
        plans.forgetAudio(ofBook: nil)
        audioRevision += 1
        announcedChapters = []
    }
}
