import Foundation
import ListeningContracts
import TTSPlanning

/// Why a call of `AudioStore` that is neither a sink's nor a reader's did not happen.
public enum AudioStoreError: Error, Equatable, Sendable {
    /// The index could not be read or refused the change. No file was touched.
    case index
    /// A directory could not be made or removed (`errno`).
    case io(code: Int32)
}

/// An amount of stored audio: what a change would invalidate, or what was removed.
///
/// The same value is the preview of a change and the report of having made it, so the two
/// can be compared (PLAN 6.2: "shows how much stored audio it invalidates").
public struct StoredAudioAmount: Sendable, Equatable {
    /// The pieces whose files go, in index order (for retention: in eviction order).
    public var pieceIDs: [UUID]
    /// The size of those files.
    public var byteCount: Int64
    /// Seconds of audio at 1x that stop being usable. For a rule change this also counts
    /// sentences of pieces that stay because other sentences of theirs are still valid.
    public var seconds: TimeInterval

    public init(pieceIDs: [UUID] = [], byteCount: Int64 = 0, seconds: TimeInterval = 0) {
        self.pieceIDs = pieceIDs
        self.byteCount = byteCount
        self.seconds = seconds
    }

    public static let nothing = StoredAudioAmount()
}

/// One voice's stored audio in a chapter (`AudioStore.storedAudio`), as the planners
/// read it.
public struct StoredVoiceAudio: Sendable {
    /// Which of the chapter's sentences have stored audio: built from the `.complete` rows.
    public var coverage: CoverageMap
    /// Sentence ranges this voice gave no usable audio for (`PieceState.unusable`): the
    /// planner asks no cloud request of this voice for them. A sentence whose TTS text has
    /// changed since is free again by itself, because the same hash rule decides.
    public var excluded: [Range<Int>]

    public init(coverage: CoverageMap, excluded: [Range<Int>]) {
        self.coverage = coverage
        self.excluded = excluded
    }
}

/// A chapter that has stored audio.
public struct StoredChapter: Sendable, Hashable {
    public var bookID: String
    public var chapterIndex: Int

    public init(bookID: String, chapterIndex: Int) {
        self.bookID = bookID
        self.chapterIndex = chapterIndex
    }
}

/// A piece the process did not settle before it ended, handed back to be ended
/// (`SynthesisScheduler.discardLeftovers` keeps nothing of it, decision 81).
public struct Leftover: Sendable {
    /// The row as it was planned.
    public let record: PieceRecord
    /// Sealed: `bytes` has ended. End it with `fail(keeping:)`, see `PieceSink`.
    public let sink: any PieceSink

    public init(record: PieceRecord, sink: any PieceSink) {
        self.record = record
        self.sink = sink
    }
}

/// What a reconciliation of the index with the files did.
public struct Reconciliation: Sendable {
    /// Every leftover that is not settled yet, those found by an earlier pass included.
    public var leftovers: [Leftover]
    /// Rows removed because their file was missing, empty or of another size.
    public var removedRows: Int
    /// Files removed because no row stood for them.
    public var removedFiles: Int
    public var freedBytes: Int64
    /// The stored (`.complete`, settled) pieces the pass left in the index, in index order:
    /// what `AudioStore.applyRetention` would read. The launch hands them to it, so that the
    /// library is not read twice in a row.
    public var stored: [PieceSummary]

    public init(
        leftovers: [Leftover] = [], removedRows: Int = 0, removedFiles: Int = 0, freedBytes: Int64 = 0,
        stored: [PieceSummary] = []
    ) {
        self.leftovers = leftovers
        self.removedRows = removedRows
        self.removedFiles = removedFiles
        self.freedBytes = freedBytes
        self.stored = stored
    }
}

/// How much audio one book has stored (the storage management screen, PLAN 6.3).
public struct BookAudioSummary: Sendable, Equatable, Identifiable {
    public var bookID: String
    public var pieceCount: Int
    public var byteCount: Int64
    /// Seconds of audio at 1x.
    public var seconds: TimeInterval
    /// The part of the above that is pinned, which the size cap does not count.
    public var pinnedByteCount: Int64
    public var pinnedSeconds: TimeInterval

    public init(
        bookID: String, pieceCount: Int = 0, byteCount: Int64 = 0, seconds: TimeInterval = 0,
        pinnedByteCount: Int64 = 0, pinnedSeconds: TimeInterval = 0
    ) {
        self.bookID = bookID
        self.pieceCount = pieceCount
        self.byteCount = byteCount
        self.seconds = seconds
        self.pinnedByteCount = pinnedByteCount
        self.pinnedSeconds = pinnedSeconds
    }

    public var id: String { bookID }
}
