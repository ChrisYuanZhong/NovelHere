import CoreModel
import Foundation
import GRDB

/// A place the user marked in a book.
public struct Bookmark: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var bookID: String
    public var position: TextPosition
    /// `ChapterRecord.textHash` of the chapter when the bookmark was made (PLAN 4.1).
    public var chapterTextHash: String
    /// The user's own note, if any.
    public var note: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(), bookID: String, position: TextPosition, chapterTextHash: String,
        note: String? = nil, createdAt: Date
    ) {
        self.id = id
        self.bookID = bookID
        self.position = position
        self.chapterTextHash = chapterTextHash
        self.note = note
        self.createdAt = createdAt
    }
}

/// The `bookmark` table. Called by the reader and the bookmark list.
///
/// A book has at most one bookmark at a place: saving a second one there throws
/// `StorageError.duplicate`.
public struct BookmarkRepository: Sendable {
    let core: DatabaseCore

    /// Adds the bookmark, or replaces the one with the same id. Throws
    /// `StorageError.unknownBook` when the book has no row.
    public func save(_ bookmark: Bookmark) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO bookmark (id, bookID, chapterIndex, utf16Offset, chapterTextHash, note, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET
                        bookID = excluded.bookID, chapterIndex = excluded.chapterIndex,
                        utf16Offset = excluded.utf16Offset, chapterTextHash = excluded.chapterTextHash,
                        note = excluded.note, createdAt = excluded.createdAt
                    """,
                arguments: [
                    bookmark.id.uuidString, bookmark.bookID, bookmark.position.chapterIndex,
                    bookmark.position.utf16Offset, bookmark.chapterTextHash, bookmark.note, bookmark.createdAt.stored,
                ])
        }
    }

    /// Removing a bookmark that does not exist is not an error.
    public func remove(id: UUID) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM bookmark WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// A book's bookmarks in reading order.
    public func bookmarks(bookID: String) async throws(StorageError) -> [Bookmark] {
        try await core.asyncRead { try Self.fetch($0, bookID: bookID) }
    }

    /// A book's bookmarks in reading order: now and after every change to them.
    public func observe(bookID: String) -> AsyncStream<[Bookmark]> {
        core.observe { try Self.fetch($0, bookID: bookID) }
    }

    private static func fetch(_ db: Database, bookID: String) throws -> [Bookmark] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM bookmark WHERE bookID = ? ORDER BY chapterIndex, utf16Offset", arguments: [bookID]
        ).map { row in
            Bookmark(
                id: try UUID(stored: row["id"]), bookID: row["bookID"],
                position: TextPosition(chapterIndex: row["chapterIndex"], utf16Offset: row["utf16Offset"]),
                chapterTextHash: row["chapterTextHash"], note: row["note"], createdAt: Date(stored: row["createdAt"]))
        }
    }
}
