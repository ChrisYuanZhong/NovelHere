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

/// The listening position of each book (PLAN 6.11: written at every sentence boundary;
/// reading and listening positions are separate). Implemented in the facade over
/// `Storage.PositionRepository` (kind `.listening`) and by in-memory fakes in tests.
///
/// Invariant: `save` is one transaction that survives the death of the process once it
/// returns. The coordinator calls it only from its position writer, a task that is never
/// cancelled (a GRDB call from a cancelled task does not run at all).
public protocol ListeningPositionStore: Sendable {
    func save(_ position: StoredListeningPosition, bookID: String) async throws
    func position(bookID: String) async throws -> StoredListeningPosition?
}
