import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

/// A chapter of a book.
public struct ChapterKey: Sendable, Hashable {
    public var bookID: String
    public var chapterIndex: Int

    public init(bookID: String, chapterIndex: Int) {
        self.bookID = bookID
        self.chapterIndex = chapterIndex
    }
}

/// The stored audio of one cloud voice for a chapter.
public struct VoiceCoverage: Sendable {
    /// The config whose voice this is: the one whose requests made the audio, or the
    /// first in the user's order with this fingerprint.
    public let configID: String
    public let fingerprint: VoiceFingerprint
    /// Built from `.complete` pieces only (`AudioStore.coverage`), over the sentences of
    /// `PreparedChapter.sentences(speakingTitle:)`.
    public let coverage: CoverageMap

    public init(configID: String, fingerprint: VoiceFingerprint, coverage: CoverageMap) {
        self.configID = configID
        self.fingerprint = fingerprint
        self.coverage = coverage
    }
}

/// A response that is still arriving (PLAN 6.7 rule 5: played through from its start while
/// it arrives). Its sink was opened at `responseStarted`; when the response ends the piece
/// leaves `ChapterAudio.arriving` and, if anything was kept, appears in the coverage of its
/// voice under the same `pieceID`, reading the same file.
public struct ArrivingPiece: Sendable {
    public let pieceID: UUID
    public let configID: String
    public let fingerprint: VoiceFingerprint
    /// The sentences of the request, skipped ones included (`PlannedPiece.sentenceRange`).
    public let sentenceRange: Range<Int>
    /// The spoken sentences in audio order: one per entry of the piece.
    public let spokenSentences: [Int]
    /// The growing file: `PieceSink.bytes`. Readers suspend until bytes arrive.
    public let bytes: any PieceByteSource
    /// Where each spoken sentence starts as far as the audio received so far shows
    /// (`PieceAnalyzer.provisionalOffsets`), one per entry of `spokenSentences`; nil until
    /// the first estimate. Estimates have confidence 0 until audio confirms them: audio is
    /// entered only at `isEntryPoint` offsets (PLAN 6.4 rule 3), highlight may use any.
    public let provisionalOffsets: [StoredPiece.SentenceOffset]?

    public init(
        pieceID: UUID, configID: String, fingerprint: VoiceFingerprint, sentenceRange: Range<Int>,
        spokenSentences: [Int], bytes: any PieceByteSource, provisionalOffsets: [StoredPiece.SentenceOffset]? = nil
    ) {
        self.pieceID = pieceID
        self.configID = configID
        self.fingerprint = fingerprint
        self.sentenceRange = sentenceRange
        self.spokenSentences = spokenSentences
        self.bytes = bytes
        self.provisionalOffsets = provisionalOffsets
    }

    /// Index into `spokenSentences` of `sentence`; nil when it is not spoken in this piece.
    public func entryIndex(ofSentence sentence: Int) -> Int? {
        spokenSentences.firstIndex(of: sentence)
    }
}

/// Where the audio of one sentence comes from, by the rule of `ChapterAudio.source`.
public enum SentenceAudioSource: Sendable {
    /// Stored audio: `voices[voiceIndex]`'s piece at `location`.
    case stored(voiceIndex: Int, location: CoverageMap.Location)
    /// `arriving[arrivingIndex]`, at its entry `entryIndex`.
    case arriving(arrivingIndex: Int, entryIndex: Int)
    /// The sentence needs no audio (empty TTS text): playback passes over it.
    case skipped
    /// No cloud voice will be asked for it: the on-device voice speaks it at once.
    case localOnly
    /// Nothing is there yet; cloud audio may still come (waiting for network, then the
    /// on-device voice after the grace).
    case missing
}

/// Everything playback may play in one chapter right now. Made by the scheduler, which
/// knows what is stored, what is arriving and what it will never ask a cloud voice for;
/// read by the coordinator, which plays from it and asks nothing else about cloud audio.
///
/// Sent as `SchedulerEvent.audio` whenever it changes for a chapter the scheduler plans in
/// (a sink opened, a piece settled, a range excluded, the voice order changed), and
/// returned by `SynthesisScheduling.chapterAudio(for:)` on request.
public struct ChapterAudio: Sendable {
    public let chapter: ChapterKey
    /// The chapter's sentences as planning and playback use them
    /// (`PreparedChapter.sentences(speakingTitle:)` with the demand's setting): the
    /// sentences every coverage map here was built over.
    public let sentences: [TTSSentence]
    /// The cloud voices playback may use here, preferred first: the config in use, then the
    /// other enabled configs in the user's order (so what a lower config stored is played
    /// out after a return to a higher one, PLAN 6.7). Empty while the on-device voice was
    /// chosen (`VoicePreference.onDevice`).
    public let voices: [VoiceCoverage]
    /// Responses still arriving, in sentence order.
    public let arriving: [ArrivingPiece]
    /// Sentence ranges no cloud voice will be asked for: excluded for every usable config
    /// (a silent 200, a piece rejected twice, nothing to say: PLAN 6.7), every sentence while
    /// no config is usable or the on-device voice was chosen.
    public let localOnly: [Range<Int>]
    /// Raised by the scheduler at every change of this chapter's audio. A reader that has
    /// seen a higher revision of the chapter ignores a lower one.
    public let revision: UInt64

    public init(
        chapter: ChapterKey, sentences: [TTSSentence], voices: [VoiceCoverage], arriving: [ArrivingPiece],
        localOnly: [Range<Int>], revision: UInt64
    ) {
        self.chapter = chapter
        self.sentences = sentences
        self.voices = voices
        self.arriving = arriving
        self.localOnly = localOnly
        self.revision = revision
    }

    /// Where sentence `index` is played from. A skipped sentence is `skipped`. Otherwise
    /// voices are tried in order; for each, its stored audio first, then a response of that
    /// voice still arriving. Then `localOnly`, else `missing`. An index outside the chapter
    /// is `missing`.
    ///
    /// The coordinator decides with this alone, so the preference order is defined once.
    public func source(forSentence index: Int) -> SentenceAudioSource {
        guard sentences.indices.contains(index) else { return .missing }
        if sentences[index].isSkipped { return .skipped }
        for (voiceIndex, voice) in voices.enumerated() {
            if let location = voice.coverage.location(covering: index) {
                return .stored(voiceIndex: voiceIndex, location: location)
            }
            for (arrivingIndex, piece) in arriving.enumerated() where piece.fingerprint == voice.fingerprint {
                if let entry = piece.entryIndex(ofSentence: index) {
                    return .arriving(arrivingIndex: arrivingIndex, entryIndex: entry)
                }
            }
        }
        if localOnly.contains(where: { $0.contains(index) }) { return .localOnly }
        return .missing
    }
}
