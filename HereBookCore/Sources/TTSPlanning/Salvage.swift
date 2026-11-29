import CoreModel
import Foundation

/// What is kept and what is asked for again after a response was cut off mid-transfer
/// (PLAN 6.7 rule 5: the same text is not bought twice).
///
/// The received part is aligned on its own and kept up to its last high-confidence sentence
/// boundary. Only the sentences after it are requested again, under rule 3.
public struct Salvage: Sendable, Hashable {
    /// The piece as it was sent.
    public let original: PlannedPiece
    /// The sentences whose audio is kept, as a piece of their own; nil when nothing is kept.
    public let kept: PlannedPiece?
    /// The sentences whose audio did not arrive, as one piece (possibly larger than any cap:
    /// it is never sent as such, only counted and planned from); nil when everything is kept.
    public let lost: PlannedPiece?
    /// The request to send next: a rule-3 piece (whole sentences, at most 80 characters and
    /// no larger than what was kept; one sentence when nothing was kept) that starts at the
    /// first sentence not kept. It never contains a kept sentence. Nil when everything is
    /// kept. What it leaves of `lost` is a hole like any other and is planned later under the
    /// ladder.
    public let retry: PlannedPiece?

    /// Sentence indices to request again; nil when everything is kept.
    public var remaining: Range<Int>? { lost?.sentenceRange }

    /// Characters of TTS text that were sent and whose audio is not kept.
    public var lostCharacterCount: Int { lost?.characterCount ?? 0 }

    /// Counted characters lost: those of the sentences not kept (PLAN 6.6, 6.7 "Response
    /// started, then dropped"). `billableCount` is the provider's counter for one text
    /// (Han ×2, everything else ×1), supplied by the caller so that this module does not
    /// depend on the config module. Per-request markup is not included: add it only when
    /// nothing was kept, since the kept part already carries it.
    public func lostBillable(_ billableCount: (String) -> Int) -> Int {
        lost.map { billableCount($0.ttsText) } ?? 0
    }

    /// Counted characters of the sentences that were kept.
    public func keptBillable(_ billableCount: (String) -> Int) -> Int {
        kept.map { billableCount($0.ttsText) } ?? 0
    }

    /// The partial piece to store: the kept sentences with the audio up to the last
    /// high-confidence boundary. Nil when nothing is kept.
    ///
    /// - `duration`: seconds (1x) of audio kept, that is the time of that boundary.
    /// - `sentenceOffsets`: one per kept sentence, from aligning the received part; dropped
    ///   (nil) when the count does not match.
    /// - `byteCount`: bytes of the stored file after truncating it at the boundary.
    public func storedPiece(
        id: UUID = UUID(),
        bookID: String,
        chapterIndex: Int,
        fingerprint: VoiceFingerprint,
        duration: TimeInterval,
        sentenceOffsets: [StoredPiece.SentenceOffset]? = nil,
        byteCount: Int,
        isPinned: Bool = false,
        createdAt: Date
    ) -> StoredPiece? {
        guard let kept else { return nil }
        return StoredPiece(
            id: id,
            bookID: bookID,
            chapterIndex: chapterIndex,
            utf16Range: kept.utf16Range,
            sentences: kept.sentences,
            fingerprint: fingerprint,
            duration: duration,
            sentenceOffsets: sentenceOffsets.flatMap { $0.count == kept.sentences.count ? $0 : nil },
            byteCount: byteCount,
            isPinned: isPinned,
            createdAt: createdAt
        )
    }
}

extension PiecePlanner {
    /// Salvage after a mid-transfer drop (PLAN 6.7 rule 5).
    ///
    /// - `piece`: the request that was cut off; it must have been planned from this planner's
    ///   sentences.
    /// - `lastConfirmedEntry`: index into `piece.sentences` (spoken sentences in audio order)
    ///   of the last sentence whose **end** boundary was detected with high confidence in the
    ///   received part. Nil when no boundary was found: nothing is kept. An index at or past
    ///   the last sentence keeps the whole piece.
    /// - `maxRetryCharacters`: the rule-3 cap for the retry, at most 80.
    ///
    /// Skipped sentences stay with the sentence before them, as in planning.
    public func salvage(
        _ piece: PlannedPiece,
        lastConfirmedEntry: Int?,
        maxRetryCharacters: Int = PiecePlanner.smallPieceCharacters
    ) -> Salvage {
        let range = piece.sentenceRange
        guard range.lowerBound >= 0, range.upperBound <= sentences.count, !range.isEmpty else {
            return Salvage(original: piece, kept: nil, lost: nil, retry: nil)
        }
        let spoken = range.filter { !sentences[$0].isSkipped }
        let keptCount = min(max((lastConfirmedEntry ?? -1) + 1, 0), spoken.count)

        // The first sentence that is asked for again: the spoken sentence after the last one kept.
        let cut = keptCount == spoken.count ? range.upperBound
            : keptCount == 0 ? range.lowerBound
            : spoken[keptCount]
        let kept = keptCount > 0 ? makePiece(range.lowerBound..<cut, sizeLimit: piece.sizeLimit) : nil
        guard keptCount < spoken.count else {
            return Salvage(original: piece, kept: kept, lost: nil, retry: nil)
        }
        let lostRange = cut..<range.upperBound
        let lost = makePiece(lostRange, sizeLimit: piece.sizeLimit)
        let retry = firstPieceAfterTrouble(
            in: lostRange, maxCharacters: maxRetryCharacters, lastDeliveredCharacters: kept?.characterCount ?? 0)
        return Salvage(original: piece, kept: kept, lost: lost, retry: retry)
    }
}
