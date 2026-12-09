import CoreModel
import Foundation
import ListeningContracts

// The steps of `importBook` and `reimport` around the conversion (`BookStaging`): the
// duplicate check, the record, and moving a staged directory into place with its rows.

extension BookLibrary {
    /// Between the steps of an import: a canceled task stops with `.canceled`.
    static func checkCancellation() throws(BookImportFailure) {
        if Task.isCancelled { throw .canceled }
    }

    /// The book whose `source.sha256` holds this hash, if any (`SourceHashIndex`).
    nonisolated func book(withSourceHash hash: String) throws(BookImportFailure) -> BookRecord? {
        let bookID = try sourceHashes.bookID(withHash: hash) { () throws(BookImportFailure) in try storedSourceHashes() }
        guard let bookID else { return nil }
        do {
            return try catalog.book(id: bookID)
        } catch {
            throw .storage
        }
    }

    /// The `source.sha256` of every book with rows, by book id.
    private nonisolated func storedSourceHashes() throws(BookImportFailure) -> [String: String] {
        let books: [BookRecord]
        do {
            books = try catalog.books()
        } catch {
            throw .storage
        }
        var hashes: [String: String] = [:]
        for book in books {
            let file = BookFiles.sourceHashFile(in: layout.directory(ofBook: book.id))
            hashes[book.id] = try? String(contentsOf: file, encoding: .utf8)
        }
        return hashes
    }

    /// The book's row: its metadata, with the language its text is in when it declares none
    /// (`LanguageDetection`).
    nonisolated func record(of source: OpenedSource, staged: BookStaging.Staged, bookID: String) -> BookRecord {
        var metadata = source.metadata
        if LanguageDetection.isUndeclared(metadata.language),
           let detected = LanguageDetection.language(of: staged.languageSample) {
            metadata.language = detected
        }
        return BookRecord(
            id: bookID, metadata: metadata, format: source.format,
            sourceFileName: BookFiles.sourceFileName(for: source.format.rawValue), sourceEncoding: source.sourceEncoding,
            toc: staged.toc, chapterCount: staged.chapters.count, importedAt: dates.now(),
            styleVersion: Self.currentStyleVersion)
    }

    /// Moves a new book's staged directory to `<bookID>/` and inserts its rows, on the
    /// actor and without suspending. The duplicate check runs again first: another import
    /// of the same file may have been committed while this one was converting (both passed
    /// `importBook`'s check), and two books of one file would mean two positions and the
    /// audio bought twice. Returns that book when there is one; then nothing of this import
    /// stays.
    ///
    /// The last point where a cancellation stops the import is before the move; when the
    /// insert fails, the directory goes again.
    func commitImport(
        of book: BookRecord, chapters: [ChapterRecord], from staged: URL, sourceHash: String
    ) throws(BookImportFailure) -> BookRecord? {
        let directory = layout.directory(ofBook: book.id)
        do throws(BookImportFailure) {
            try Self.checkCancellation()
            if let existing = try self.book(withSourceHash: sourceHash) {
                LibraryFiles.remove(staged)
                return existing
            }
            try LibraryFiles.move(staged, to: directory)
        } catch {
            LibraryFiles.remove(staged)
            throw error
        }
        LibraryFiles.syncDirectory(root)
        do {
            try catalog.insert(book, chapters: chapters)
        } catch {
            LibraryFiles.remove(directory)
            throw .storage
        }
        sourceHashes.set(sourceHash, ofBook: book.id)
        dropCaches(ofBook: book.id)
        return nil
    }

    /// Swaps a re-imported book's staged directory in and replaces its rows, on the actor
    /// and without suspending, so that no chapter request sees one version's rows with the
    /// other's files:
    ///
    /// 1. `<bookID>/` -> `importing/<bookID>.previous`
    /// 2. the staged directory -> `<bookID>/`
    /// 3. `BookCatalog.replaceContents`, with the chapters that moved (`ChapterMoves`,
    ///    from the rows before)
    /// 4. `importing/<bookID>.previous` removed, the source hash and caches updated,
    ///    `.bookReplaced` sent.
    ///
    /// A failure undoes steps 1 and 2; it is `.unknownBook` when the book has no row any
    /// more (deleted while its re-import was converting). A process killed between 1 and 3
    /// leaves the old rows and the old files apart; `removeOrphanedDirectories()` puts the
    /// old files back.
    func commitReplacement(
        of book: BookRecord, chapters: [ChapterRecord], from staged: URL, sourceHash: String
    ) throws(BookImportFailure) {
        let current = layout.directory(ofBook: book.id)
        let previous = layout.setAsideDirectory(ofBook: book.id)
        do {
            try Self.checkCancellation()
        } catch {
            LibraryFiles.remove(staged)
            throw error
        }
        let moves: [Int: Int]
        do {
            moves = ChapterMoves.between(old: try catalog.chapters(bookID: book.id), new: chapters)
        } catch {
            LibraryFiles.remove(staged)
            throw .storage
        }
        LibraryFiles.remove(previous)
        let hadDirectory = LibraryFiles.isDirectory(current)
        do throws(BookImportFailure) {
            if hadDirectory { try LibraryFiles.move(current, to: previous) }
            do throws(BookImportFailure) {
                try LibraryFiles.move(staged, to: current)
            } catch {
                if hadDirectory { try? LibraryFiles.move(previous, to: current) }
                throw error
            }
        } catch {
            LibraryFiles.remove(staged)
            throw error
        }
        LibraryFiles.syncDirectory(root)
        do {
            try catalog.replaceContents(of: book, chapters: chapters, movingChapters: moves)
        } catch {
            LibraryFiles.remove(current)
            if hadDirectory { try? LibraryFiles.move(previous, to: current) }
            throw hasNoRow(bookID: book.id) ? .unknownBook : .storage
        }
        LibraryFiles.remove(previous)
        sourceHashes.set(sourceHash, ofBook: book.id)
        dropCaches(ofBook: book.id)
        broadcaster.yield(.bookReplaced(bookID: book.id))
    }

    /// True when the catalog says the book has no row; false when it has one or cannot be
    /// read.
    nonisolated func hasNoRow(bookID: String) -> Bool {
        do {
            return try catalog.book(id: bookID) == nil
        } catch {
            return false
        }
    }
}
