import Foundation
import GRDB

/// One buffering job (PLAN 9): "buffer these chapters of this book ahead of listening".
///
/// The job holds the range and how far it is. The audio it bought is in the audio index,
/// and what is still missing is what the coverage map says is a hole, so a job never has
/// to remember single pieces. The rules that run a job are `Listening`'s (M6).
public struct OfflineJob: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable, Hashable, Codable, CaseIterable {
        /// Not started yet.
        case waiting
        case running
        /// Stopped by the user or by the rules of PLAN 6.7 and 9; continues later.
        case paused
        /// Nothing in the range is left to buy.
        case finished
    }

    public var id: UUID
    public var bookID: String
    /// Chapter indexes the job covers.
    public var chapters: Range<Int>
    public var state: State
    /// Characters of TTS text in the range when the job was made, and how many of them
    /// have stored audio: the progress bar.
    public var totalCharacters: Int
    public var completedCharacters: Int
    public var createdAt: Date
    /// When the job was last written.
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), bookID: String, chapters: Range<Int>, state: State = .waiting,
        totalCharacters: Int, completedCharacters: Int = 0, createdAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.bookID = bookID
        self.chapters = chapters
        self.state = state
        self.totalCharacters = totalCharacters
        self.completedCharacters = completedCharacters
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// The `offlineJob` table: the persistent job queue of PLAN 9, as far as storing it goes.
/// Called by the buffering-job manager of `Listening` and by the screens that list jobs.
///
/// A book's jobs are removed with the book.
public struct OfflineJobRepository: Sendable {
    let core: DatabaseCore

    /// Adds a waiting job, stamped with the database's `DateSource`. Throws
    /// `StorageError.unknownBook` when the book has no row.
    public func create(
        bookID: String, chapters: Range<Int>, totalCharacters: Int
    ) async throws(StorageError) -> OfflineJob {
        let now = core.dateSource.now()
        let job = OfflineJob(
            bookID: bookID, chapters: chapters, totalCharacters: totalCharacters, createdAt: now, updatedAt: now)
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO offlineJob (id, bookID, firstChapter, endChapter, state, totalCharacters,
                        completedCharacters, createdAt, updatedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    job.id.uuidString, job.bookID, job.chapters.lowerBound, job.chapters.upperBound,
                    job.state.rawValue, job.totalCharacters, job.completedCharacters, job.createdAt.stored,
                    job.updatedAt.stored,
                ])
        }
        return job
    }

    /// Writes the job's range, state and progress (the checkpoint after a piece) and
    /// returns it with its new `updatedAt`. The book and `createdAt` of a job do not
    /// change. Throws `StorageError.notFound` when the job has no row.
    @discardableResult
    public func update(_ job: OfflineJob) async throws(StorageError) -> OfflineJob {
        var updated = job
        updated.updatedAt = core.dateSource.now()
        let stamped = updated
        return try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    UPDATE offlineJob SET firstChapter = ?, endChapter = ?, state = ?, totalCharacters = ?,
                        completedCharacters = ?, updatedAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    stamped.chapters.lowerBound, stamped.chapters.upperBound, stamped.state.rawValue,
                    stamped.totalCharacters, stamped.completedCharacters, stamped.updatedAt.stored,
                    stamped.id.uuidString,
                ])
            guard db.changesCount == 1 else { throw StorageError.notFound }
            guard let row = try Row.fetchOne(
                db, sql: "SELECT * FROM offlineJob WHERE id = ?", arguments: [stamped.id.uuidString]) else {
                throw StorageError.notFound
            }
            return try Self.job(row)
        }
    }

    /// Cancelling a job is removing it. A job that does not exist is not an error.
    public func remove(id: UUID) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM offlineJob WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// The jobs of one book, or all of them for nil, oldest first.
    public func jobs(bookID: String? = nil) async throws(StorageError) -> [OfflineJob] {
        try await core.asyncRead { try Self.fetch($0, bookID: bookID) }
    }

    /// Every job, oldest first: now and after every change to a job.
    public func observe() -> AsyncStream<[OfflineJob]> {
        core.observe { try Self.fetch($0, bookID: nil) }
    }

    private static func fetch(_ db: Database, bookID: String?) throws -> [OfflineJob] {
        try Row.fetchAll(
            db,
            sql: "SELECT * FROM offlineJob WHERE :bookID IS NULL OR bookID = :bookID ORDER BY createdAt, rowid",
            arguments: ["bookID": bookID]
        ).map(job)
    }

    private static func job(_ row: Row) throws -> OfflineJob {
        let first: Int = row["firstChapter"]
        let end: Int = row["endChapter"]
        guard first <= end, let state = OfflineJob.State(rawValue: row["state"]) else { throw StorageError.corruptRow }
        return OfflineJob(
            id: try UUID(stored: row["id"]), bookID: row["bookID"], chapters: first..<end, state: state,
            totalCharacters: row["totalCharacters"], completedCharacters: row["completedCharacters"],
            createdAt: Date(stored: row["createdAt"]), updatedAt: Date(stored: row["updatedAt"]))
    }
}
