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
    /// The sentences this voice is current for (requests-6 §3.2): nil for every sentence
    /// (the first voice, the current voice at its speed); for a lower voice only the ranges
    /// the voices before it gave nothing usable for, which were handed on to it (PLAN 6.7).
    /// Elsewhere its audio is the Short-term Buffer.
    public let servesOnly: [Range<Int>]?

    public init(configID: String, fingerprint: VoiceFingerprint, coverage: CoverageMap, servesOnly: [Range<Int>]? = nil) {
        self.configID = configID
        self.fingerprint = fingerprint
        self.coverage = coverage
        self.servesOnly = servesOnly
    }

    /// Whether this voice is current for sentence `index`.
    public func serves(_ index: Int) -> Bool {
        servesOnly.map { ranges in ranges.contains { $0.contains(index) } } ?? true
    }
}

/// Stored audio of a chapter that is not of the current voice and speed but may still
/// play (requests-6 decision 51): a download's coverage, or the short-term buffer of
/// another voice or speed. Made by the scheduler from the download holds and the stored
/// fingerprints; read by `ChapterAudio.source(forSentence:order:cloudCanPlay:previous:)`.
public struct SourcedCoverage: Sendable {
    /// Where the audio comes from.
    public enum Origin: Sendable, Hashable {
        /// A download's audio: the pieces its hold holds.
        case download(DownloadID)
        /// Short-term audio of another voice or speed that no download holds.
        case buffer

        /// The Play First source this origin is.
        public var source: PlaybackSource {
            switch self {
            case .download: .downloads
            case .buffer: .buffer
            }
        }
    }

    public let origin: Origin
    /// The config whose key made it (for the buffer, the first config with that voice, or
    /// empty); may no longer be in the roster, so the label is `voiceName`.
    public let configID: String
    /// Every piece of this coverage has exactly this fingerprint (speed included).
    public let fingerprint: VoiceFingerprint
    /// The voice's display name as the download recorded it, or for the buffer the voice
    /// name (a config's name when one has that voice), for the status line ("From download
    /// · Xiaoxiao 1.2×").
    public let voiceName: String
    /// The speed the audio was made at (1 for a Fixed Speed voice).
    public let speed: Double
    /// When the download was made, or the buffer's newest piece: the last tie-break between
    /// fallbacks of one origin (newest first).
    public let madeAt: Date
    /// Built from `.complete` pieces of `fingerprint` over the chapter's sentences.
    public let coverage: CoverageMap

    public init(
        origin: Origin, configID: String, fingerprint: VoiceFingerprint, voiceName: String, speed: Double, madeAt: Date,
        coverage: CoverageMap
    ) {
        self.origin = origin
        self.configID = configID
        self.fingerprint = fingerprint
        self.voiceName = voiceName
        self.speed = speed
        self.madeAt = madeAt
        self.coverage = coverage
    }

    /// The download this audio belongs to; nil for the buffer.
    public var downloadID: DownloadID? {
        switch origin {
        case .download(let id): id
        case .buffer: nil
        }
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
    /// The cloud voices playback may use here, preferred first: the config in use (the
    /// current voice at its speed: Current for every sentence), then the other enabled
    /// configs in the user's order, each current only where a range was handed on to it
    /// (`VoiceCoverage.servesOnly`, requests-6 §3.2). Configs with one fingerprint are one
    /// entry (decision 52). Empty while the on-device voice was chosen
    /// (`VoicePreference.onDevice`).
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
    /// Fallback coverage of this chapter (requests-6 decision 51): every download that holds
    /// audio here, one entry per download and fingerprint, and one Short-term Buffer entry
    /// per other stored fingerprint, made from the pieces no download holds. A download
    /// made with the current voice and speed may be listed too; its audio is also in
    /// `voices`, and Play First's order decides (`source(forSentence:order:cloudCanPlay:
    /// previous:)`). Never counted as coverage or exclusions of the current voice: the
    /// planner keeps buying for the current settings, except where a source ranked above
    /// Current covers.
    public let fallbacks: [SourcedCoverage]

    public init(
        chapter: ChapterKey, sentences: [TTSSentence], voices: [VoiceCoverage], arriving: [ArrivingPiece],
        localOnly: [Range<Int>], revision: UInt64, fallbacks: [SourcedCoverage] = []
    ) {
        self.chapter = chapter
        self.sentences = sentences
        self.voices = voices
        self.arriving = arriving
        self.localOnly = localOnly
        self.revision = revision
        self.fallbacks = fallbacks
    }

    /// Where sentence `index` is played from. A skipped sentence is `skipped`. Otherwise
    /// voices are tried in order; for each, its stored audio first, then a response of that
    /// voice still arriving. Then `localOnly`, else `missing`. An index outside the chapter
    /// is `missing`.
    ///
    /// The coordinator decides with this alone, so the preference order is defined once.
    /// It is the Current half of Play First; `source(forSentence:order:cloudCanPlay:
    /// previous:)` adds the buffer and the downloads.
    public func source(forSentence index: Int) -> SentenceAudioSource {
        guard sentences.indices.contains(index) else { return .missing }
        if sentences[index].isSkipped { return .skipped }
        if let current = currentSource(forSentence: index) { return current }
        if localOnly.contains(where: { $0.contains(index) }) { return .localOnly }
        return .missing
    }

    /// Stored or arriving audio of a current voice for sentence `index` (in range, not
    /// skipped): `.stored` or `.arriving`, else nil. A lower voice counts only where it
    /// serves (`VoiceCoverage.servesOnly`).
    func currentSource(forSentence index: Int) -> SentenceAudioSource? {
        for (voiceIndex, voice) in voices.enumerated() where voice.serves(index) {
            if let location = voice.coverage.location(covering: index) {
                return .stored(voiceIndex: voiceIndex, location: location)
            }
            for (arrivingIndex, piece) in arriving.enumerated() where piece.fingerprint == voice.fingerprint {
                if let entry = piece.entryIndex(ofSentence: index) {
                    return .arriving(arrivingIndex: arrivingIndex, entryIndex: entry)
                }
            }
        }
        return nil
    }
}
