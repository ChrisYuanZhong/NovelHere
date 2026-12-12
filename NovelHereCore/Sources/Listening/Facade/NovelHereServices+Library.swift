import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import Storage

// The library (PLAN 2, 4): the list, import, re-import of an updated file, delete.
extension NovelHereServices {
    /// The library, most recently imported first: now and after every change.
    public func books() -> AsyncStream<[BookRecord]> {
        storage.lasting { [books = database.books] in books.observeBooks() }
    }

    /// The library as stored now, most recently imported first, read once (`books()`
    /// without following it); nil when it can't be read.
    public func currentBooks() async -> [BookRecord]? {
        await Self.currentBooks(database.books)
    }

    /// Off the main actor: the whole shelf is read.
    @concurrent
    nonisolated static func currentBooks(_ repository: BookRepository) async -> [BookRecord]? {
        try? repository.books()
    }

    /// `BookLibrary.importBook`; the conversion runs off the main actor.
    public func importBook(
        from url: URL, options: BookImportOptions = BookImportOptions(),
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws(BookImportFailure) -> ImportResult {
        try await library.importBook(from: url, options: options, progress: progress)
    }

    /// The book on the shelf that `book`, just imported, may be an earlier file of (PLAN 2:
    /// "re-import of an updated file keeps position and audio"): another book of the same
    /// format (MOBI and AZW3 count as one, `BookFormat.isSameKind`), title and author, the
    /// most recently imported first. Nil when there is none or the list cannot be read. A
    /// file byte for byte the same is `.duplicate` already.
    public func earlierVersion(of book: BookRecord) async -> BookRecord? {
        await Self.earlierVersion(of: book, books: database.books)
    }

    /// Off the main actor: the whole shelf is read.
    @concurrent
    nonisolated static func earlierVersion(of book: BookRecord, books repository: BookRepository) async -> BookRecord? {
        guard let books = try? repository.books() else { return nil }
        return books
            .filter {
                $0.id != book.id && $0.format.isSameKind(as: book.format) && $0.metadata.title == book.metadata.title
                    && $0.metadata.author == book.metadata.author
            }
            .max { $0.importedAt < $1.importedAt }
    }

    /// Makes `newer`'s file the file of the book `olderID` (`BookLibrary.reimport`: the same
    /// book, its reading and listening positions, bookmarks and stored audio following their
    /// chapters), then deletes `newer`, so one book stays. `options` as for the import of
    /// `newer` (the TXT encoding the user picked, if any).
    public func replaceBook(
        id olderID: String, withImported newer: BookRecord, options: BookImportOptions = BookImportOptions(),
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws(BookReplacementFailure) -> BookRecord {
        guard let file = library.sourceFileURL(of: newer) else { throw .importing(.unknownBook) }
        let updated: BookRecord
        do throws(BookImportFailure) {
            updated = try await library.reimport(bookID: olderID, from: file, options: options, progress: progress)
        } catch {
            throw .importing(error)
        }
        do throws(BookDeletionFailure) {
            try await deleteBook(id: newer.id)
        } catch {
            throw .removingCopy(error)
        }
        return updated
    }

    /// Deletes a book in the order `BookCatalog` requires: closes it in the coordinator if
    /// it is open, `SynthesisScheduling.forgetBook`, then `BookLibrary.deleteBook` (audio,
    /// rows, directory).
    public func deleteBook(id: String) async throws(BookDeletionFailure) {
        if coordinator.snapshot.book?.bookID == id {
            await coordinator.closeBook()
        }
        await scheduler.forgetBook(id)
        do throws(BookDeletionFailure) {
            try await library.deleteBook(id: id)
        } catch {
            // The book stays: its download goes on, or says why it waits.
            await scheduler.bookDeletionFailed(id)
            throw error
        }
        // Only once it is gone, also when it was not open: a deletion that failed keeps the
        // book's active listening progress (decision 91).
        await coordinator.forgetActiveProgress(bookID: id)
    }
}

/// Why `NovelHereServices.replaceBook` did not finish.
public enum BookReplacementFailure: Error, Equatable, Sendable {
    /// The earlier book could not take the new file: it is as it was, and so is the new one.
    case importing(BookImportFailure)
    /// The earlier book has the new file; the new copy could not be deleted and stays on
    /// the shelf.
    case removingCopy(BookDeletionFailure)
}
