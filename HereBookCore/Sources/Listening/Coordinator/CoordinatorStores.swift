import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

/// The stored pieces as playback reads them. Implemented in the facade over `AudioStore`
/// (`bytes(for:)`, `record(of:)`, `markPlayed(_:behind:)`) and by fakes in tests; called by
/// the coordinator only.
///
/// Invariants: as `AudioStore`'s. `bytes(for:)` serves a piece whose response is still
/// arriving as well as a stored one, and throws `PieceReadError.removed` for one that is
/// gone. `markPlayed` never throws: a failure only costs retention recency.
public protocol PieceAudioSource: Sendable {
    func bytes(for pieceID: UUID) async throws(PieceReadError) -> any PieceByteSource
    /// The row, for what `StoredPiece` does not carry: `speechStart`, `speechEnd` and
    /// `speechLevelDBFS`. Nil when there is no such row.
    func record(of pieceID: UUID) async -> PieceRecord?
    /// The pieces were heard now; with `behind` `.keepAll` they are pinned as well.
    func markPlayed(_ pieceIDs: [UUID], behind: BufferSettings.Behind) async
}

/// A listening position as stored (PLAN 4.1: position plus the chapter's text hash).
public struct StoredListeningPosition: Sendable, Equatable {
    public var position: TextPosition
    /// `ChapterRecord.textHash` when it was saved: when it differs from the chapter's hash
    /// now, the text under the offset changed (a re-import) and the coordinator starts at
    /// the beginning of that chapter instead.
    public var chapterTextHash: String

    public init(position: TextPosition, chapterTextHash: String) {
        self.position = position
        self.chapterTextHash = chapterTextHash
    }
}

/// A stored position with when it was saved (decision 68: Stop compares the two kinds'
/// dates, `LastProgress`).
public struct DatedPosition: Sendable, Equatable {
    public var stored: StoredListeningPosition
    public var savedAt: Date

    public init(stored: StoredListeningPosition, savedAt: Date) {
        self.stored = stored
        self.savedAt = savedAt
    }
}

/// Both of a book's positions as stored, with their dates.
public struct StoredBookPositions: Sendable, Equatable {
    public var reading: DatedPosition?
    public var listening: DatedPosition?

    public init(reading: DatedPosition? = nil, listening: DatedPosition? = nil) {
        self.reading = reading
        self.listening = listening
    }
}

/// The reading position Stop writes with its delete (decision 68): `position`, unless the
/// book's reading row changed since `ifUnchangedSince` (nil: unless the book has one), so a
/// reading save that lands after Stop read the row wins.
public struct StopReading: Sendable, Equatable {
    public var position: TextPosition
    public var ifUnchangedSince: Date?

    public init(position: TextPosition, ifUnchangedSince: Date?) {
        self.position = position
        self.ifUnchangedSince = ifUnchangedSince
    }
}

/// The listening position of each book (PLAN 6.11: written at every sentence boundary;
/// reading and listening positions are separate), and Stop's clear of it (decision 68).
/// Implemented in the facade over `Storage.PositionRepository` and by in-memory fakes in
/// tests.
///
/// Invariant: `save` and `clear` are each one transaction that survives the death of the
/// process once it returns. The coordinator calls them only from its position writer, a task
/// that is never canceled (a GRDB call from a canceled task does not run at all).
public protocol ListeningPositionStore: Sendable {
    func save(_ position: StoredListeningPosition, bookID: String) async throws
    func position(bookID: String) async throws -> StoredListeningPosition?
    /// Both of a book's positions as stored, with when each was saved: Stop, and a resume
    /// with no listening position.
    func positions(bookID: String) async throws -> StoredBookPositions
    /// Stop: deletes the listening position and, with `reading`, sets the reading position
    /// there (its chapter's hash, stamped now) unless that row changed since
    /// `ifUnchangedSince`; one transaction. Nothing to delete is not an error.
    func clear(bookID: String, reading: StopReading?) async throws
    /// Names the book whose listening is the active listening progress, or none (decision
    /// 91).
    func setActive(bookID: String?) async throws
}

extension ListeningPositionStore {
    /// A store that keeps no active book (tests that do not look at it).
    public func setActive(bookID: String?) async throws {}
}
