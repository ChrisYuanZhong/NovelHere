import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

/// What the stored audio covers, and what a change of rules or of a voice would cost
/// (PLAN 6.2). Called by `Listening`'s planners and by the settings screens.
extension AudioStore {
    /// Which of the chapter's sentences have stored audio for one voice: built from the
    /// `.complete` rows only. Validity is the per-sentence TTS-text hash, so neither the
    /// request size nor the sentence split the pieces were made under matters.
    public func coverage(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) throws(AudioStoreError) -> CoverageMap {
        let pieces = try records(bookID: bookID, chapterIndex: chapterIndex)
            .filter { $0.state == .complete }
            .map(\.piece)
        return CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: pieces)
    }

    /// Sentence ranges this voice gave no usable audio for (`PieceState.unusable`): the
    /// planner asks no cloud request of this voice for them. A sentence whose TTS text has
    /// changed since is free again by itself, because the same hash rule decides.
    public func excludedSentenceRanges(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) throws(AudioStoreError) -> [Range<Int>] {
        let pieces = try records(bookID: bookID, chapterIndex: chapterIndex)
            .filter { $0.state == .unusable }
            .map(\.piece)
        return Self.servedRanges(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: pieces)
    }

    /// Sentence ranges whose audio is on its way or waiting to be salvaged: every piece
    /// whose sink has not ended. They count as covered for every planner (PLAN 6.7 rule 5),
    /// so pass them as `inFlight` to `CoverageMap.holes`, next to the requests that have
    /// been sent and not answered yet, which only the scheduler knows.
    public func unsettledSentenceRanges(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) -> [Range<Int>] {
        let pieces = open.values.map(\.record.piece).filter { $0.bookID == bookID }
        return Self.servedRanges(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: pieces)
    }

    /// The distinct fingerprints that have stored (`.complete`) audio in a chapter, in the
    /// order of their first piece: one index read, from which the scheduler builds the
    /// coverage of other voices and speeds, such as a download's (design-3 §7.3).
    public func storedFingerprints(bookID: String, chapterIndex: Int) throws(AudioStoreError) -> [VoiceFingerprint] {
        let rows: [PieceSummary]
        do {
            rows = try index.summaries(bookID: bookID)
        } catch {
            throw .index
        }
        var seen: Set<VoiceFingerprint> = []
        var result: [VoiceFingerprint] = []
        for row in rows where row.chapterIndex == chapterIndex && row.state == .complete && open[row.id] == nil {
            if seen.insert(row.fingerprint).inserted { result.append(row.fingerprint) }
        }
        return result
    }

    /// The row of a piece: what `StoredPiece` does not carry, `speechEnd` (where a join in
    /// the middle of a paragraph may stop) and `speechLevelDBFS` (what the on-device voice
    /// is gain-matched to). Nil when there is no such row.
    public func record(of pieceID: UUID) throws(AudioStoreError) -> PieceRecord? {
        do {
            return try index.record(id: pieceID)
        } catch {
            throw .index
        }
    }

    // MARK: - Rule changes

    /// The chapters that have stored audio, of one book or of the library, in index order:
    /// where a change of rules has to be previewed.
    public func chaptersWithAudio(bookID: String? = nil) throws(AudioStoreError) -> [StoredChapter] {
        let rows: [PieceSummary]
        do {
            rows = try index.summaries(bookID: bookID)
        } catch {
            throw .index
        }
        var chapters: [StoredChapter] = []
        for row in rows where row.state == .complete {
            let chapter = StoredChapter(bookID: row.bookID, chapterIndex: row.chapterIndex)
            if chapters.last != chapter { chapters.append(chapter) }
        }
        return chapters
    }

    /// What giving the chapter the sentences `proposed` instead of `current` would
    /// invalidate, over every voice that has audio for it. Changes nothing.
    ///
    /// `pieceIDs` and `byteCount`: the pieces that would serve no sentence any more.
    /// `seconds`: all audio that stops being usable.
    public func invalidationPreview(
        bookID: String, chapterIndex: Int, current: [TTSSentence], proposed: [TTSSentence]
    ) throws(AudioStoreError) -> StoredAudioAmount {
        try invalidation(bookID: bookID, chapterIndex: chapterIndex, current: current, proposed: proposed).amount
    }

    /// Removes the pieces `invalidationPreview` names for the same arguments, rows and
    /// files together, and returns what it would have returned. Not calling this is "keep
    /// the old audio": every row stays as it is, and the audio is valid again as soon as
    /// the sentences speak the old text again.
    @discardableResult
    public func removeInvalidated(
        bookID: String, chapterIndex: Int, current: [TTSSentence], proposed: [TTSSentence]
    ) throws(AudioStoreError) -> StoredAudioAmount {
        let invalid = try invalidation(bookID: bookID, chapterIndex: chapterIndex, current: current, proposed: proposed)
        let removed = try removeStored(invalid.rows)
        note(.pieceDiscarded, count: removed.pieceIDs.count, bytes: removed.byteCount)
        return invalid.amount
    }

    private func invalidation(
        bookID: String, chapterIndex: Int, current: [TTSSentence], proposed: [TTSSentence]
    ) throws(AudioStoreError) -> (amount: StoredAudioAmount, rows: [PieceSummary]) {
        let complete = try records(bookID: bookID, chapterIndex: chapterIndex)
            .filter { $0.state == .complete && open[$0.id] == nil }
        var voices: [VoiceFingerprint] = []
        for record in complete where !voices.contains(record.piece.fingerprint) {
            voices.append(record.piece.fingerprint)
        }
        var dead: Set<UUID> = []
        var amount = StoredAudioAmount()
        for voice in voices {
            let map = CoverageMap(
                chapterIndex: chapterIndex, fingerprint: voice, sentences: current, pieces: complete.map(\.piece))
            dead.formUnion(map.invalidated(by: proposed))
            amount.seconds += map.invalidatedDuration(by: proposed)
        }
        let rows = complete.filter { dead.contains($0.id) }.map(\.summary)
        amount.pieceIDs = rows.map(\.id)
        amount.byteCount = rows.reduce(0) { $0 + Int64($1.byteCount) }
        return (amount, rows)
    }

    // MARK: - Shared

    private func records(bookID: String, chapterIndex: Int) throws(AudioStoreError) -> [PieceRecord] {
        do {
            return try index.records(bookID: bookID, chapterIndex: chapterIndex)
        } catch {
            throw .index
        }
    }

    /// Maximal runs of sentences that `pieces` speak for this voice, by the rule of
    /// `CoverageMap`.
    private static func servedRanges(
        chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence], pieces: [StoredPiece]
    ) -> [Range<Int>] {
        guard !pieces.isEmpty else { return [] }
        let map = CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: pieces)
        var ranges: [Range<Int>] = []
        for index in sentences.indices where map.isCovered(index) {
            if let last = ranges.last, last.upperBound == index {
                ranges[ranges.count - 1] = last.lowerBound..<index + 1
            } else {
                ranges.append(index..<index + 1)
            }
        }
        return ranges
    }
}
