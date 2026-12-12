import Synchronization

/// The SHA-256 of every book's source file (its `source.sha256`), for an import's duplicate
/// check (`BookLibrary.importBook`). Read from the books' files on first use, then kept in
/// step by the steps that change them: an import's and a re-import's commit, and deleting
/// a book. Used both off the library's actor (the check before converting) and on it (the
/// check again at commit); the lock is held while the files are first read, so an update
/// made meanwhile waits and is not lost.
final class SourceHashIndex: Sendable {
    /// Book id -> source hash; nil until read.
    private let hashes = Mutex<[String: String]?>(nil)

    /// The id of a book whose source has this hash, if any; `read` gives every book's, the
    /// first time.
    func bookID(
        withHash hash: String, reading read: () throws(BookImportFailure) -> [String: String]
    ) throws(BookImportFailure) -> String? {
        try hashes.withLock { (hashes: inout [String: String]?) throws(BookImportFailure) -> String? in
            if hashes == nil { hashes = try read() }
            return hashes?.first { $0.value == hash }?.key
        }
    }

    /// The book's source is now the file with this hash (an import or a re-import).
    func set(_ hash: String, ofBook bookID: String) {
        hashes.withLock { $0?[bookID] = hash }
    }

    /// The book is gone.
    func remove(bookID: String) {
        hashes.withLock { _ = $0?.removeValue(forKey: bookID) }
    }
}
