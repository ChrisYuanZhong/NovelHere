/// Why a call into `Storage` failed. Every error the module throws is one of these: an
/// SQLite error is reduced to its result code, because its message quotes the statement
/// and its arguments, and those can be a book's text or a config's JSON.
public enum StorageError: Error, Equatable, Sendable {
    /// A row with the same primary key or the same unique place exists.
    case duplicate
    /// The row to change is not there.
    case notFound
    /// The row names a book that has no `book` row.
    case unknownBook
    /// `BookCatalog`: the chapters do not belong to the book, are not numbered
    /// 0..<chapterCount, or their byte ranges are not back to back from 0.
    case invalidChapters
    /// A config's JSON or name still holds something `SecretRedaction` or Storage's own
    /// search takes for a secret (see `CloudConfigRepository`).
    case unredactedSecret
    /// A config's key fingerprint has the shape of a key (see `DiagnosticLabel`).
    case invalidKeyFingerprint
    /// A value that cannot be written (a number that is not finite, for example).
    case invalidValue
    /// A stored value could not be read back.
    case corruptRow
    /// The file was written by a later version of the app: it has schema steps this
    /// version does not know. It is not opened.
    case newerSchema
    /// The calling task was cancelled before the transaction ran.
    case cancelled
    /// SQLite's extended result code.
    case database(code: Int32)
    /// The database's directory could not be created (Cocoa error code).
    case file(code: Int)
}
