import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import Storage

// The library (PLAN 2, 4): the list, import, delete.
extension HereBookServices {
    /// The library, most recently imported first: now and after every change.
    public func books() -> AsyncStream<[BookRecord]> {
        storage.lasting { [books = database.books] in books.observeBooks() }
    }

    /// `BookLibrary.importBook`; the conversion runs off the main actor.
    public func importBook(
        from url: URL, options: BookImportOptions = BookImportOptions(),
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws(BookImportFailure) -> ImportResult {
        try await library.importBook(from: url, options: options, progress: progress)
    }

    /// Deletes a book in the order `BookCatalog` requires: closes it in the coordinator if
    /// it is open, `SynthesisScheduling.forgetBook`, then `BookLibrary.deleteBook` (audio,
    /// rows, directory).
    public func deleteBook(id: String) async throws(BookDeletionFailure) {
        if coordinator.snapshot.book?.bookID == id {
            await coordinator.closeBook()
        }
        await scheduler.forgetBook(id)
        try await library.deleteBook(id: id)
    }
}
