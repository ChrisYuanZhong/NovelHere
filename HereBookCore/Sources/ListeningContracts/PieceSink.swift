import Foundation
import TTSPlanning

public enum PieceReadError: Error, Equatable, Sendable {
    /// The piece is gone: discarded after a failed response, evicted or deleted.
    case removed
    /// The file could not be read (`errno`).
    case io(code: Int32)
}

/// How much of a piece's file can be read right now.
public struct PieceByteProgress: Sendable, Equatable {
    /// Bytes on disk that `read` can return.
    public var availableBytes: Int
    /// No more bytes will come: the sink was sealed or ended, the piece was stored long
    /// ago, or it is a leftover of a process that was killed.
    public var hasEnded: Bool

    public init(availableBytes: Int, hasEnded: Bool) {
        self.availableBytes = availableBytes
        self.hasEnded = hasEnded
    }
}

/// The bytes of one piece's file, readable from the start while the response that fills
/// it is still arriving (PLAN 6.7 rule 5: a response is played through from its start).
///
/// Implemented by `AudioStore` (for a piece being written and for a stored one). Read by
/// `AudioCodec`, which decodes and analyzes from it. Any number of readers may read the
/// same piece at their own offsets.
///
/// Invariants:
/// - `read(at:maxLength:)` returns between 1 and `maxLength` bytes as soon as at least one
///   byte exists at `offset`. While the response is still arriving and no byte exists
///   there yet, it suspends until one does or the bytes end. Once they have ended, a read
///   at or past their length returns empty data: that is the end of the piece.
/// - The bytes end when the sink is sealed (`PieceSink.seal`), which happens before the
///   piece is settled: a reader can reach the end of a response, and the analysis that
///   `finish` and `fail(keeping:)` need can be made, while the row is still `.partial`.
///   The source of a stored piece and of a leftover of a killed process has always ended.
/// - Bytes that were returned once never change. A piece that is cut for salvage only
///   loses bytes past the cut; a reader past the cut sees the end.
/// - It throws `PieceReadError.removed` once the piece is gone, also to readers that were
///   suspended, and `CancellationError` when the reading task is canceled, also while it
///   is suspended: a canceled reader returns at once, it does not wait for the next byte.
public protocol PieceByteSource: Sendable {
    func read(at offset: Int, maxLength: Int) async throws -> Data
    func progress() async -> PieceByteProgress
}

/// The part of a cut response that is kept (PLAN 6.7 rule 5): the sentences up to the last
/// high-confidence boundary of the received audio, and the audio up to that boundary.
public struct SalvagedAudio: Sendable, Equatable {
    /// From the first to the last kept sentence, in the chapter's display text.
    public var utf16Range: Range<Int>
    /// The kept spoken sentences, in audio order.
    public var sentences: [StoredPiece.SentenceEntry]
    /// The length the file is cut to: a frame boundary found by `AudioCodec`, not larger
    /// than what was received.
    public var byteCount: Int
    /// Timing of the kept audio; `duration` is the time of the cut.
    public var timing: PieceTiming

    public init(utf16Range: Range<Int>, sentences: [StoredPiece.SentenceEntry], byteCount: Int, timing: PieceTiming) {
        self.utf16Range = utf16Range
        self.sentences = sentences
        self.byteCount = byteCount
        self.timing = timing
    }

    /// From `Salvage.kept` of `PiecePlanner.salvage`.
    public init(kept: PlannedPiece, byteCount: Int, timing: PieceTiming) {
        self.init(utf16Range: kept.utf16Range, sentences: kept.sentences, byteCount: byteCount, timing: timing)
    }
}

public enum PieceWriteError: Error, Equatable, Sendable {
    /// The sink is sealed or ended (`append`), or ended (`finish`, `fail`,
    /// `failAsUnusable`); also when the piece's row has vanished from the index (its book
    /// was deleted).
    case closed
    /// A salvage that keeps more bytes than were received, or no sentence. From `finish`:
    /// the file is not a whole response as far as the sink can tell (no byte arrived, an
    /// earlier `fail(keeping:)` cut it, or it is a leftover). The sink is still open
    /// either way.
    case invalidSalvage
    /// The file could not be written, synced or renamed (`errno`). From `finish`, also
    /// when an earlier `append` failed: the file has a gap, so it can only be cut or
    /// discarded.
    case io(code: Int32)
    /// The index refused the change. The piece is still partial; the call may be repeated.
    case index
}

/// Where the bytes of one response go while it arrives.
///
/// Implemented by `AudioStore`, which hands one out for a piece as planned (`duration` 0,
/// no offsets, `byteCount` 0) and records it in the index as `.partial`, and one for every
/// leftover it finds at launch. Called by `Listening`'s scheduler from the code that
/// receives the provider's events.
///
/// **When it is opened.** At `SynthesisEvent.responseStarted` with an audio answer
/// (`ResponseHead.isAudio` and a 2xx status), not before the request is sent: `beginText`
/// and `synthesize` follow `CloudGate.nextAction` without a suspension point, a rejected
/// request (429, 401, 5xx) costs no row and no file, and nothing is lost by waiting
/// because events are handed over in order. If the sink cannot be opened or a write
/// throws, the request is not canceled: its events are received to the end, it is settled
/// with nothing kept, and no further text is sent until a sink can be opened again.
///
/// The sink does not know who is listening: bytes land in the file whether or not anything
/// plays them, and a reader that goes away changes nothing (PLAN 6.7 rule 5). No call of
/// the sink observes task cancellation: a caller that was canceled still has its bytes
/// written and its piece ended.
///
/// Invariants:
/// - `append` writes in call order to a partial file next to the final one (never in
///   `Caches`, PLAN 11) and wakes readers of `bytes`.
/// - `seal` says that no more bytes will come (the provider's `finished` event arrived,
///   whatever it says). `bytes` then has ended, so the analysis can read to the end;
///   `append` throws `PieceWriteError.closed`. The row stays `.partial`. Sealing twice, or
///   after the end, does nothing. `finish` and `fail(keeping:)` with a salvage seal first
///   when nobody did; the two endings that keep nothing do not (below).
/// - Exactly one of `finish`, `fail` and `failAsUnusable` ends the sink; `append` and a
///   second end throw `PieceWriteError.closed` after that.
/// - `finish`: sync the file, rename it to its final name, then update the index row to
///   `.complete` with the timing and the byte count, in one transaction (PLAN 11). If a
///   step throws, the piece is still partial and the call may be repeated; a step that was
///   already done (the rename) is skipped. A row that has vanished (the book was deleted)
///   is not put back: the file is removed and the call throws `closed`. It refuses a file
///   that is not a whole response, without ending the sink: `invalidSalvage` when no byte
///   arrived, when an earlier `fail(keeping:)` cut the file before a later step of it
///   threw, and for a leftover; `io` when an `append` had failed. The scheduler then ends
///   the sink with `fail(keeping:)`, from an analysis of the bytes as a cut response.
/// - `fail(keeping:)` with a salvage: cut the file to `salvage.byteCount`, then as
///   `finish`, with the piece shrunk to the kept sentences. With nil: remove the row, then
///   the file. Not sealed first: readers that are waiting for bytes get
///   `PieceReadError.removed`, never an end that would pass for a whole response.
/// - `failAsUnusable`: the whole response arrived and is unusable for this voice
///   (`ReceivedAudioVerdict.silentOrTooShort`: PLAN 6.7 "never re-sent to the same
///   voice"). The piece's row becomes `.unusable` in one transaction, so that the verdict
///   is never lost between discarding the audio and remembering it, then the file goes;
///   as with `fail(keeping: nil)`, readers get `PieceReadError.removed`. When the index
///   refuses, the sink is sealed, still open, and the call may be repeated. Works for a
///   leftover as well.
/// - A sink that is dropped without an ending (the app was killed) leaves its file and its
///   `.partial` row behind. Such a **leftover** is found at the next launch: the file is
///   under its partial name or, when the process died between the rename and the index
///   update, under its final name. Either way `AudioStore` hands it back as a sealed sink,
///   together with its row as planned (`AudioStore`'s `Leftover { record, sink }`): the
///   planned sentences are what its bytes are analyzed against. A leftover is never taken
///   for a whole response and never completed from its row: the caller analyzes its bytes
///   as a cut response and ends it with `fail(keeping:)` (a file that is in fact whole
///   keeps every sentence, because its last sentence ends in the trailing silence).
/// - The usage ledger books the request of a leftover as lost in full at that launch
///   (`UsageLedger` cannot tell which request a file belonged to). What is salvaged from a
///   leftover is kept and played, and its sentences are credited back to the ledgers of
///   the configs with the piece's voice (`SynthesisScheduler.salvageLeftovers`,
///   `UsageLedger.creditSalvagedOrphans`): PLAN 6.6 counts kept sentences as received.
public protocol PieceSink: Sendable {
    /// `StoredPiece.id` of the piece being written.
    var pieceID: UUID { get }
    /// What has been written so far, and what will be.
    var bytes: any PieceByteSource { get }
    func append(_ data: Data) async throws
    /// No more bytes will come. The piece is not settled by this.
    func seal() async
    /// The response ended complete and audible. Returns the piece as it is now stored.
    func finish(_ timing: PieceTiming) async throws -> StoredPiece
    /// The response did not arrive whole (the transport said so, or the audio did:
    /// `ReceivedAudioVerdict.cut`), or is a leftover. Returns the stored piece when
    /// something was kept.
    @discardableResult
    func fail(keeping salvage: SalvagedAudio?) async throws -> StoredPiece?
    /// The response ended whole and gave nothing usable for this voice: its sentences are
    /// recorded as unusable for it, and nothing is kept.
    func failAsUnusable() async throws
}
