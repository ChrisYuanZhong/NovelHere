import CoreModel
import Foundation
import GRDB

/// Which of a book's two positions (PLAN 6.11: reading and listening are kept apart).
public enum PositionKind: String, Sendable, Hashable, Codable, CaseIterable {
    case reading
    case listening
}

/// Where the reader or the listener is in a book (PLAN 4.1).
public struct SavedPosition: Sendable, Equatable {
    public var bookID: String
    public var kind: PositionKind
    public var position: TextPosition
    /// `ChapterRecord.textHash` of the chapter when the position was saved. When it differs
    /// from the chapter's hash now, the text under the offset has changed (a re-import).
    public var chapterTextHash: String
    public var updatedAt: Date

    public init(bookID: String, kind: PositionKind, position: TextPosition, chapterTextHash: String, updatedAt: Date) {
        self.bookID = bookID
        self.kind = kind
        self.position = position
        self.chapterTextHash = chapterTextHash
        self.updatedAt = updatedAt
    }
}

/// A book's two positions together, as the UI observes them.
public struct BookPositions: Sendable, Equatable {
    public var reading: SavedPosition?
    public var listening: SavedPosition?

    public init(reading: SavedPosition? = nil, listening: SavedPosition? = nil) {
        self.reading = reading
        self.listening = listening
    }
}

/// Every position of every kind, as one read of the table sees them (decision 68): the library
/// follows both kinds in one observation, so a Stop's delete and write (one transaction)
/// reach it as one value, never one kind changed without the other.
public struct PositionRows: Sendable, Equatable {
    /// Most recently updated first.
    public var reading: [SavedPosition]
    /// Most recently updated first.
    public var listening: [SavedPosition]

    public init(reading: [SavedPosition] = [], listening: [SavedPosition] = []) {
        self.reading = reading
        self.listening = listening
    }
}

/// The reading position a Stop writes with its delete (decision 68): its place and its
/// chapter's text hash, stamped now, unless the row changed since `ifUnchangedSince` (a
/// reading save that landed after Stop read the row wins). Nil `ifUnchangedSince`: only when
/// the book has no reading row.
public struct ConditionalReadingWrite: Sendable, Equatable {
    public var position: TextPosition
    public var chapterTextHash: String
    public var ifUnchangedSince: Date?

    public init(position: TextPosition, chapterTextHash: String, ifUnchangedSince: Date?) {
        self.position = position
        self.chapterTextHash = chapterTextHash
        self.ifUnchangedSince = ifUnchangedSince
    }
}

/// The `position` table. Called by the reader (reading position) and by `Listening`, which
/// writes the playhead at every sentence boundary (PLAN 6.11) and reads it to resume.
public struct PositionRepository: Sendable {
    let core: DatabaseCore

    /// Sets one position of a book, stamped with the database's `DateSource`, and returns
    /// what was stored. Throws `StorageError.unknownBook` when the book has no row.
    @discardableResult
    public func save(
        _ position: TextPosition, kind: PositionKind, bookID: String, chapterTextHash: String
    ) async throws(StorageError) -> SavedPosition {
        let saved = SavedPosition(
            bookID: bookID, kind: kind, position: position, chapterTextHash: chapterTextHash,
            updatedAt: core.dateSource.now())
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO position (bookID, kind, chapterIndex, utf16Offset, chapterTextHash, updatedAt)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT (bookID, kind) DO UPDATE SET
                        chapterIndex = excluded.chapterIndex, utf16Offset = excluded.utf16Offset,
                        chapterTextHash = excluded.chapterTextHash, updatedAt = excluded.updatedAt
                    """,
                arguments: [
                    bookID, kind.rawValue, position.chapterIndex, position.utf16Offset, chapterTextHash,
                    saved.updatedAt.stored,
                ])
        }
        return saved
    }

    /// Stop (decision 68): deletes the book's listening position and, with `reading`, sets
    /// its reading position there, stamped with the database's `DateSource`, unless the row
    /// was updated after `reading.ifUnchangedSince` (or, with that nil, the book has a reading
    /// row): one transaction. Nothing to delete is not an error; a book with no row deletes
    /// nothing and throws `StorageError.unknownBook` only for the reading write.
    public func clearListening(bookID: String, reading: ConditionalReadingWrite?) async throws(StorageError) {
        let now = core.dateSource.now().stored
        try await core.asyncWrite { db in
            try db.execute(
                sql: "DELETE FROM position WHERE bookID = ? AND kind = ?",
                arguments: [bookID, PositionKind.listening.rawValue])
            guard let reading else { return }
            let insert = """
                INSERT INTO position (bookID, kind, chapterIndex, utf16Offset, chapterTextHash, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?)
                """
            var arguments: StatementArguments = [
                bookID, PositionKind.reading.rawValue, reading.position.chapterIndex, reading.position.utf16Offset,
                reading.chapterTextHash, now,
            ]
            if let since = reading.ifUnchangedSince {
                arguments += [since.stored]
                try db.execute(
                    sql: insert + """

                        ON CONFLICT (bookID, kind) DO UPDATE SET
                            chapterIndex = excluded.chapterIndex, utf16Offset = excluded.utf16Offset,
                            chapterTextHash = excluded.chapterTextHash, updatedAt = excluded.updatedAt
                        WHERE position.updatedAt <= ?
                        """,
                    arguments: arguments)
            } else {
                try db.execute(sql: insert + "\nON CONFLICT (bookID, kind) DO NOTHING", arguments: arguments)
            }
        }
    }

    /// The book whose listening is the active listening progress (decision 91), as stored;
    /// nil with none. Its listening position may be gone (a write cut short): the caller
    /// checks.
    public func activeListeningBookID() async throws(StorageError) -> String? {
        try await core.asyncRead { db in
            try String.fetchOne(db, sql: "SELECT bookID FROM activeListening WHERE id = 1")
        }
    }

    /// Names the active listening progress's book (decision 91), or none. Throws
    /// `StorageError.unknownBook` for a book with no row.
    public func setActiveListening(bookID: String?) async throws(StorageError) {
        try await core.asyncWrite { db in
            if let bookID {
                try db.execute(
                    sql: """
                        INSERT INTO activeListening (id, bookID) VALUES (1, ?)
                        ON CONFLICT (id) DO UPDATE SET bookID = excluded.bookID
                        """,
                    arguments: [bookID])
            } else {
                try db.execute(sql: "DELETE FROM activeListening")
            }
        }
    }

    public func position(bookID: String, kind: PositionKind) async throws(StorageError) -> SavedPosition? {
        try await core.asyncRead { db in
            try Row.fetchOne(
                db, sql: "SELECT * FROM position WHERE bookID = ? AND kind = ?", arguments: [bookID, kind.rawValue]
            ).map(Self.position)
        }
    }

    public func positions(bookID: String) async throws(StorageError) -> BookPositions {
        try await core.asyncRead { try Self.fetchPositions($0, bookID: bookID) }
    }

    /// The positions of one kind in every book, most recently updated first: which book to
    /// resume, and the resume positions that retention keeps audio for (PLAN 6.3).
    public func recent(_ kind: PositionKind, limit: Int) async throws(StorageError) -> [SavedPosition] {
        try await core.asyncRead { try Self.fetchRecent($0, kind: kind, limit: limit) }
    }

    /// One book's positions: now and after every change to either.
    public func observe(bookID: String) -> AsyncStream<BookPositions> {
        core.observe { try Self.fetchPositions($0, bookID: bookID) }
    }

    /// `recent`, now and after every change to a position.
    public func observeRecent(_ kind: PositionKind, limit: Int) -> AsyncStream<[SavedPosition]> {
        core.observe { try Self.fetchRecent($0, kind: kind, limit: limit) }
    }

    /// Every book's positions of both kinds in one read (at most `limit` of each), now and
    /// after every change to a position: the library's one observation (decision 68).
    public func observeAll(limit: Int) -> AsyncStream<PositionRows> {
        core.observe { try Self.fetchAll($0, limit: limit) }
    }

    // MARK: - Rows

    private static func fetchAll(_ db: Database, limit: Int) throws -> PositionRows {
        let all = try Row.fetchAll(db, sql: "SELECT * FROM position ORDER BY updatedAt DESC, bookID").map(position)
        let cap = max(0, limit)
        return PositionRows(
            reading: Array(all.lazy.filter { $0.kind == .reading }.prefix(cap)),
            listening: Array(all.lazy.filter { $0.kind == .listening }.prefix(cap)))
    }

    private static func fetchPositions(_ db: Database, bookID: String) throws -> BookPositions {
        let all = try Row.fetchAll(db, sql: "SELECT * FROM position WHERE bookID = ?", arguments: [bookID])
            .map(position)
        return BookPositions(
            reading: all.first { $0.kind == .reading }, listening: all.first { $0.kind == .listening })
    }

    private static func fetchRecent(_ db: Database, kind: PositionKind, limit: Int) throws -> [SavedPosition] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM position WHERE kind = ? ORDER BY updatedAt DESC, bookID LIMIT ?",
            arguments: [kind.rawValue, max(0, limit)]
        ).map(position)
    }

    private static func position(_ row: Row) throws -> SavedPosition {
        guard let kind = PositionKind(rawValue: row["kind"]) else { throw StorageError.corruptRow }
        return SavedPosition(
            bookID: row["bookID"], kind: kind,
            position: TextPosition(chapterIndex: row["chapterIndex"], utf16Offset: row["utf16Offset"]),
            chapterTextHash: row["chapterTextHash"], updatedAt: Date(stored: row["updatedAt"]))
    }
}
