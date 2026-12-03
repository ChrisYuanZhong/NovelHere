import CoreModel
import Foundation
import TTSPlanning

/// What a row of the audio index stands for.
public enum PieceState: String, Sendable, Hashable, Codable, CaseIterable {
    /// The response is still arriving, or the app ended before the piece was settled (a
    /// leftover, see `PieceSink`): the bytes are in the partial file or, after a kill
    /// between rename and index update, already under the final name. Not part of any
    /// `CoverageMap`.
    case partial
    /// The response ended and the file is final: a whole response, or the kept part of one
    /// that was cut (PLAN 6.7 rule 5), which is a shorter piece and nothing less.
    case complete
    /// This voice gave no usable audio for these sentences: a piece the service rejected
    /// twice with a 400 or 415, a verdict about its text (PLAN 6.7 "marked for the next
    /// config"; other answers handed on are kept for the process only, decision 81). A row
    /// **without a file**, kept so that the verdict survives a restart. Never audio in a `CoverageMap`; `AudioStore`
    /// reports its sentences as excluded for its fingerprint while their TTS-text hashes
    /// still match. Not counted by retention; removed with its book.
    case unusable
}

/// What the sentence aligner found out about a piece's audio (PLAN 6.4). Produced by
/// `AudioCodec`, handed by `Listening` to the `PieceSink`, stored by `Storage`.
public struct PieceTiming: Sendable, Equatable, Codable {
    /// Seconds of audio at 1x in the stored file.
    public var duration: TimeInterval
    /// Where each spoken sentence starts, one per `StoredPiece.sentences` entry; nil when
    /// the piece could not be aligned (the count would not match).
    public var sentenceOffsets: [StoredPiece.SentenceOffset]?
    /// Where the first sound starts, after the silence Azure puts in front of every
    /// response (about 0.13 s); nil when unknown. A join in the middle of a paragraph may
    /// enter here instead of at 0.
    public var speechStart: TimeInterval?
    /// Where the silence after the last sentence starts (Azure pads every response with
    /// about 0.64 s); nil when unknown. A join in the middle of a paragraph may stop here.
    public var speechEnd: TimeInterval?
    /// How loud the voice is in this piece: `SpeechLevelMeter.levelDBFS` over all of its
    /// samples; nil when nothing in it was above the silence threshold. The on-device voice
    /// is gain-matched to it at a hand-off (PLAN 6.7).
    public var speechLevelDBFS: Double?

    public init(
        duration: TimeInterval, sentenceOffsets: [StoredPiece.SentenceOffset]? = nil,
        speechStart: TimeInterval? = nil, speechEnd: TimeInterval? = nil, speechLevelDBFS: Double? = nil
    ) {
        self.duration = duration
        self.sentenceOffsets = sentenceOffsets
        self.speechStart = speechStart
        self.speechEnd = speechEnd
        self.speechLevelDBFS = speechLevelDBFS
    }
}

/// The meaning of `StoredPiece.SentenceOffset.confidence`, shared by the aligner that
/// writes it and the coordinator that reads it (PLAN 6.4 rule 3: an entry point lies in a
/// detected silence; in a stored piece the coordinator also enters an estimate where no
/// unit would otherwise last more than two sentences, `PieceLayout.boundedUnits`).
public enum SentenceTiming {
    /// The shortest silence audio may be entered at (tuned on 1× audio).
    public static let minimumEntrySilenceSeconds: TimeInterval = 0.120

    /// What a pause threshold tuned on 1× audio is divided by for audio made at `speed`
    /// (the SSML prosody rate, design-2 §1.7): the speed above 1×, else 1. Faster speech
    /// has shorter pauses; slower speech has longer ones, which the 1× thresholds still
    /// find. Azure's closing silence was measured to shrink with the speed in proportion
    /// (decision 80, docs/spikes/streaming-decode.md), and its pauses are taken to do the
    /// same. A speed that is not finite counts as 1.
    public static func pauseDivisor(speed: Double) -> Double {
        speed.isFinite ? max(speed, 1) : 1
    }

    /// `minimumEntrySilenceSeconds` for audio made at `speed`.
    public static func minimumEntrySilenceSeconds(speed: Double) -> TimeInterval {
        minimumEntrySilenceSeconds / pauseDivisor(speed: speed)
    }
    /// An offset with at least this confidence lies in a detected silence of at least
    /// `minimumEntrySilenceSeconds`. The aligner gives every other offset less: an
    /// estimate, an interpolated boundary (`StoredPiece.resplit` uses 0), a silence that
    /// is too short. The first sentence of a piece starts where the audio starts and
    /// always qualifies.
    public static let entryConfidence = 0.5
}

extension StoredPiece.SentenceOffset {
    /// The offset lies in a detected silence: audio may be entered here cleanly. Sentences
    /// separated by a boundary where this is false form one skip and highlight unit; in a
    /// stored piece one of at most two sentences (`PieceLayout.boundedUnits`).
    public var isEntryPoint: Bool { confidence >= SentenceTiming.entryConfidence }
}

/// One row of the audio index (PLAN 11 `audioPiece`): a `StoredPiece` and where its file is.
///
/// Written by `AudioStore` through `AudioPieceIndex`, stored by `Storage`.
public struct PieceRecord: Sendable, Hashable, Identifiable {
    /// Book, chapter, character range, per-sentence TTS-text hashes, voice fingerprint,
    /// duration, sentence offsets with confidences, byte count, pinned, created, last
    /// played. While `state` is `.partial` or `.unusable`: the piece as planned, with
    /// `duration` 0, no offsets and `byteCount` 0.
    public var piece: StoredPiece
    /// Path of the final file relative to the audio root, with "/" separators, as
    /// `AudioStore` chose it. `Storage` stores it and gives it no meaning. An `.unusable`
    /// row has the name its file would have had; no file is there.
    public var fileName: String
    public var state: PieceState
    /// `PieceTiming.speechStart`.
    public var speechStart: TimeInterval?
    /// `PieceTiming.speechEnd`.
    public var speechEnd: TimeInterval?
    /// `PieceTiming.speechLevelDBFS`.
    public var speechLevelDBFS: Double?

    public init(
        piece: StoredPiece, fileName: String, state: PieceState,
        speechStart: TimeInterval? = nil, speechEnd: TimeInterval? = nil, speechLevelDBFS: Double? = nil
    ) {
        self.piece = piece
        self.fileName = fileName
        self.state = state
        self.speechStart = speechStart
        self.speechEnd = speechEnd
        self.speechLevelDBFS = speechLevelDBFS
    }

    public var id: UUID { piece.id }

    /// The row without its sentences and offsets.
    public var summary: PieceSummary {
        PieceSummary(
            id: piece.id, bookID: piece.bookID, chapterIndex: piece.chapterIndex, utf16Range: piece.utf16Range,
            fingerprint: piece.fingerprint, duration: piece.duration, byteCount: piece.byteCount,
            isPinned: piece.isPinned, createdAt: piece.createdAt, lastPlayed: piece.lastPlayed,
            fileName: fileName, state: state)
    }

    /// The record of a response that ended complete: the piece with its timing and size.
    public func completed(timing: PieceTiming, byteCount: Int) -> PieceRecord {
        var copy = self
        copy.state = .complete
        copy.piece.duration = timing.duration
        copy.piece.sentenceOffsets = timing.sentenceOffsets.flatMap { $0.count == copy.piece.sentences.count ? $0 : nil }
        copy.piece.byteCount = byteCount
        copy.speechStart = timing.speechStart
        copy.speechEnd = timing.speechEnd
        copy.speechLevelDBFS = timing.speechLevelDBFS
        return copy
    }

    /// The record of a response that was cut and kept in part: the piece shrinks to the
    /// kept sentences.
    public func salvaged(_ salvage: SalvagedAudio) -> PieceRecord {
        var copy = self
        copy.piece.utf16Range = salvage.utf16Range
        copy.piece.sentences = salvage.sentences
        return copy.completed(timing: salvage.timing, byteCount: salvage.byteCount)
    }

    /// The record that remembers "this voice gave nothing usable for these sentences": the
    /// piece as planned, with no audio.
    public func markedUnusable() -> PieceRecord {
        var copy = self
        copy.state = .unusable
        copy.piece.duration = 0
        copy.piece.sentenceOffsets = nil
        copy.piece.byteCount = 0
        copy.speechStart = nil
        copy.speechEnd = nil
        copy.speechLevelDBFS = nil
        return copy
    }
}

/// A row of the audio index without its sentences and offsets: what reconciliation, the
/// size cap and "remove this book's audio" read. Those passes go over the whole library,
/// and a kept audiobook has on the order of 100,000 sentence entries they have no use for.
public struct PieceSummary: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var bookID: String
    public var chapterIndex: Int
    public var utf16Range: Range<Int>
    public var fingerprint: VoiceFingerprint
    public var duration: TimeInterval
    public var byteCount: Int
    public var isPinned: Bool
    public var createdAt: Date
    public var lastPlayed: Date?
    public var fileName: String
    public var state: PieceState

    public init(
        id: UUID, bookID: String, chapterIndex: Int, utf16Range: Range<Int>, fingerprint: VoiceFingerprint,
        duration: TimeInterval, byteCount: Int, isPinned: Bool, createdAt: Date, lastPlayed: Date?,
        fileName: String, state: PieceState
    ) {
        self.id = id
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.utf16Range = utf16Range
        self.fingerprint = fingerprint
        self.duration = duration
        self.byteCount = byteCount
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastPlayed = lastPlayed
        self.fileName = fileName
        self.state = state
    }

    /// The piece as `BufferPolicy.evictionPlan` takes it, which reads no sentence. Only
    /// `.complete` rows are handed to retention.
    public var retentionPiece: StoredPiece {
        StoredPiece(
            id: id, bookID: bookID, chapterIndex: chapterIndex, utf16Range: utf16Range, sentences: [],
            fingerprint: fingerprint, duration: duration, byteCount: byteCount, isPinned: isPinned,
            createdAt: createdAt, lastPlayed: lastPlayed)
    }
}
