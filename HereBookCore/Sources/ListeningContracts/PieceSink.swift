import Foundation
import TTSPlanning

public enum PieceReadError: Error, Equatable, Sendable {
    /// The piece is gone: evicted, or its book deleted.
    case removed
    /// The response's transfer broke, or the store could not follow it (decision 81): every
    /// byte that arrived was returned, nothing more comes, and nothing of it is kept. Thrown
    /// at the end of what arrived, never in front of it, so that a reader plays all of it
    /// and then learns that the response is not whole: never an end that would pass for
    /// one.
    case broken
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
///   `finish` needs can be made, while the row is still `.partial`.
///   The source of a stored piece and of a leftover of a killed process has always ended.
/// - A sink ended with nothing kept before it was sealed (`PieceSink.fail`: a broken
///   transfer, a store that could not follow it) ends its bytes broken: a read at or past
///   their length throws `PieceReadError.broken`. A reader that has the source keeps
///   reading every byte that arrived although the piece's row and file name are gone.
/// - Bytes that were returned once never change.
/// - It throws `PieceReadError.removed` once the piece is gone (evicted, its book deleted),
///   also to readers that were suspended, and `CancellationError` when the reading task is
///   canceled, also while it is suspended: a canceled reader returns at once, it does not
///   wait for the next byte.
public protocol PieceByteSource: Sendable {
    func read(at offset: Int, maxLength: Int) async throws -> Data
    func progress() async -> PieceByteProgress
}

public enum PieceWriteError: Error, Equatable, Sendable {
    /// The sink is sealed or ended (`append`), or ended (`finish`, `fail`); also when the
    /// piece's row has vanished from the index (its book was deleted).
    case closed
    /// From `finish`: the file is not a whole response as far as the sink can tell: no
    /// byte arrived, its bytes ended broken (`fail` came first), or it is a leftover of a
    /// killed process. The sink is still open; end it with `fail`.
    case notWhole
    /// The file could not be written, synced or renamed (`errno`). From `finish`, also
    /// when an earlier `append` failed: the file has a gap, so it can only be discarded.
    case io(code: Int32)
    /// The index refused the change. The piece is still partial and the sink open; the
    /// call may be repeated.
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
/// - `seal` says that the transfer ended clean (decision 81: the provider's `finished`
///   event without an error). `bytes` then has ended, so readers and the analysis read to
///   the end; `append` throws `PieceWriteError.closed`. The row stays `.partial`. Sealing
///   twice, or after the end, does nothing. `finish` seals first when nobody did.
/// - Exactly one of `finish` and `fail` ends the sink; `append` and a second end throw
///   `PieceWriteError.closed` after that.
/// - `finish`: sync the file, rename it to its final name, then update the index row to
///   `.complete` with the timing and the byte count, in one transaction (PLAN 11). If a
///   step throws, the piece is still partial and the call may be repeated; a step that was
///   already done (the rename) is skipped. A row that has vanished (the book was deleted)
///   is not put back: the file is removed and the call throws `closed`. It refuses a file
///   that is not a whole response, without ending the sink: `notWhole` when no byte
///   arrived, after a `fail` and for a leftover, `io` when an `append` had failed. The
///   scheduler then ends the sink with nothing kept (`fail`).
/// - `fail`: nothing is kept (decision 81). Bytes that have not ended end broken first:
///   readers read every byte that arrived and then get `PieceReadError.broken`, never an
///   end that would pass for a whole response (a sealed sink's readers keep the end they
///   have). Then the row goes, then the file's name: a reader that has `bytes` keeps
///   reading what arrived until it is done, and nobody else finds the piece. When the
///   index refuses, the call throws `index` with the bytes ended broken and the row still
///   `.partial`; the call may be repeated.
/// - A sink that is dropped without an ending (the app was killed) leaves its file and its
///   `.partial` row behind. Such a **leftover** is found at the next launch: the file is
///   under its partial name or, when the process died between the rename and the index
///   update, under its final name. Either way `AudioStore` hands it back as a sealed sink,
///   together with its row as planned (`AudioStore`'s `Leftover { record, sink }`). A
///   leftover is never taken for a whole response and never completed from its row: its
///   transfer's end was never seen, so it is a broken transfer (decision 81), and the
///   caller ends it with nothing kept (`SynthesisScheduler.discardLeftovers`); its
///   sentences, a file that was in fact whole included, are bought again when needed.
///   A voice's verdict on a range ("never re-sent to the same voice", PLAN 6.7) is not an
///   ending of a sink: `AudioStore.recordUnusable` writes it for a range whose sink has
///   ended or that never had one.
/// - The usage ledger books the request of a leftover as lost in full at that launch
///   (`UsageLedger` cannot tell which request a file belonged to): nothing of it is kept,
///   and PLAN 6.6 counts only kept sentences as received.
public protocol PieceSink: Sendable {
    /// `StoredPiece.id` of the piece being written.
    var pieceID: UUID { get }
    /// What has been written so far, and what will be.
    var bytes: any PieceByteSource { get }
    func append(_ data: Data) async throws
    /// The transfer ended clean: no more bytes will come. The piece is not settled by this.
    func seal() async
    /// The response's transfer ended clean and its bytes are valid audio (decision 81).
    /// Returns the piece as it is now stored.
    func finish(_ timing: PieceTiming) async throws -> StoredPiece
    /// Nothing is kept: the response's transfer ended with an error, the store did not
    /// follow it, its body is not audio, or it is a leftover.
    func fail() async throws
}
