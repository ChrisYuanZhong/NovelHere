import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Reading stored books on the actor: rows, the mapped text file, the rules, the open EPUBs,
// and dropping what a change makes stale.

extension BookLibrary {
    /// A chapter's row and its content out of the book's mapped text file, checked against
    /// the row's hash.
    func storedChapter(bookID: String, index: Int) throws(BookTextError) -> (record: ChapterRecord, content: ChapterContent) {
        let record: ChapterRecord?
        do {
            record = try catalog.chapter(bookID: bookID, index: index)
        } catch {
            throw .storage
        }
        guard let record else {
            let book: BookRecord?
            do {
                book = try catalog.book(id: bookID)
            } catch {
                throw .storage
            }
            throw book == nil ? .unknownBook : .chapterOutOfRange(index)
        }
        guard let text = mappedText(ofBook: bookID), let content = record.content(inTextFile: text) else {
            throw .textUnavailable
        }
        return (record, content)
    }

    /// The book's `text.utf8`, memory-mapped; nil when it cannot be.
    func mappedText(ofBook bookID: String) -> Data? {
        if let text = mappedTexts.value(for: bookID) { return text }
        let url = BookFiles.textFile(in: layout.directory(ofBook: bookID))
        guard let text = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        mappedTexts.insert(text, for: bookID, cost: 1)
        return text
    }

    /// The user's rules, loaded once. Rules that were loading while `rulesChanged` ran may
    /// be stale and are loaded again, so a chapter is never prepared with rules older than
    /// the last change.
    func currentRules() async throws(BookTextError) -> [ReplacementRule] {
        while true {
            if let loadedRules { return loadedRules }
            let generation = rulesGeneration
            let loaded: [ReplacementRule]
            do {
                loaded = try await rules.replacementRules()
            } catch {
                throw .storage
            }
            if generation == rulesGeneration {
                loadedRules = loaded
                return loaded
            }
        }
    }

    /// The book's stored EPUB, opened once for the resources the reader asks for.
    func openedEPUB(ofBook bookID: String) throws(BookTextError) -> EPUBBook {
        if let book = openedEPUBs.value(for: bookID) { return book }
        let record: BookRecord?
        do {
            record = try catalog.book(id: bookID)
        } catch {
            throw .storage
        }
        guard let record else { throw .unknownBook }
        guard record.format == .epub else { throw .resourceNotFound }
        let url = layout.directory(ofBook: bookID).appendingPathComponent(record.sourceFileName)
        let book: EPUBBook
        do {
            book = try EPUBBook(url: url)
        } catch {
            throw .textUnavailable
        }
        openedEPUBs.insert(book, for: bookID, cost: 1)
        return book
    }

    /// Forgets everything held for a book whose files or rows changed or went.
    func dropCaches(ofBook bookID: String) {
        preparedChapters.removeAll { $0.bookID == bookID }
        mappedTexts.removeValue(for: bookID)
        openedEPUBs.removeValue(for: bookID)
        outlines.removeValue(for: bookID)
    }
}
