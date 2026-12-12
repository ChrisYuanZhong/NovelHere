import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Reading stored books on the actor: rows, the mapped text file, the rules, the open sources,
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
    /// the last change. While a `rulesChanged` is loading them, nothing else does: its load
    /// is waited for, so that an older list cannot replace the one it brings.
    func currentRules() async throws(BookTextError) -> [ReplacementRule] {
        while true {
            if let loadedRules { return loadedRules }
            if pendingRuleChanges > 0, let ruleChange {
                await ruleChange.value
                continue
            }
            let generation = rulesGeneration
            let loaded: [ReplacementRule]
            do {
                loaded = try await rules.replacementRules()
            } catch {
                throw .storage
            }
            if generation == rulesGeneration {
                loadedRules = loaded
                // Rules are back after a `rulesChanged` that lost them: this request is
                // served under them, and everyone else is told to fetch anew.
                if rulesLost { announceRecoveredRules() }
                return loaded
            }
        }
    }

    /// The book's stored source, opened once for the resources the reader asks for (the
    /// pictures of an EPUB, MOBI/AZW3, FB2, DOCX, HTML or Markdown book; a TXT, RTF or PDF
    /// book has none). Opening runs off the actor, as some formats convert the whole book
    /// to open it (FB2, DOCX, HTML, Markdown: about a second for a long one), and the
    /// pictures of one chapter, asked for together, wait for one opening.
    ///
    /// The opened book is kept only while its opening is still the book's
    /// (`openingSources`): `dropCaches` for this book (replaced, restyled or deleted
    /// meanwhile) takes the opening off, so a source opened from the old files is handed to
    /// the requests that waited for it and not kept. Changes to other books do not matter.
    func openedSource(ofBook bookID: String) async throws(BookTextError) -> any BookSource {
        if let book = openedSources.value(for: bookID) { return book }
        let opening: Task<(any BookSource)?, Never>
        if let current = openingSources[bookID] {
            opening = current
        } else {
            let location = try sourceLocation(ofBook: bookID)
            let rules = BookImportOptions().chapterRules
            opening = Task.detached(priority: Task.currentPriority) {
                try? OpenedSource.open(
                    location.url, as: location.format, title: nil, txtEncoding: location.encoding, chapterRules: rules
                ).book
            }
            openingSources[bookID] = opening
        }
        let book = await opening.value
        // The first request back keeps the book; the others that waited find it kept.
        if openingSources[bookID] == opening {
            openingSources[bookID] = nil
            if let book { openedSources.insert(book, for: bookID, cost: 1) }
        }
        guard let book else { throw .textUnavailable }
        return book
    }

    /// Where the book's stored source is and its format; `.resourceNotFound` for a book of
    /// a format without resources.
    /// `encoding`: the one the user picked for a Markdown file (`BookRecord.sourceEncoding`).
    private func sourceLocation(
        ofBook bookID: String
    ) throws(BookTextError) -> (url: URL, format: BookFormat, encoding: String.Encoding?) {
        let record: BookRecord?
        do {
            record = try catalog.book(id: bookID)
        } catch {
            throw .storage
        }
        guard let record else { throw .unknownBook }
        guard record.format.hasResources, BookFiles.isPlainName(bookID), BookFiles.isPlainName(record.sourceFileName)
        else { throw .resourceNotFound }
        return (
            layout.directory(ofBook: bookID).appendingPathComponent(record.sourceFileName), record.format,
            record.sourceEncoding.flatMap(TextEncodings.encoding(ianaName:)))
    }

    /// Forgets everything made from a book's rows and files, which changed: its chapters are
    /// made again from what is stored now. The rules left out of the book stay out
    /// (decision 121): a restyle, which calls this, keeps the text and announces nothing, so
    /// the reader and the listening layer keep chapters made without those rules, and the
    /// chapters made from here on must be of the same text. `forgetBook` is for a book whose
    /// text is another or gone.
    func dropCaches(ofBook bookID: String) {
        dropShownText(ofBook: bookID)
        replacers[bookID] = nil
        mappedTexts.removeValue(for: bookID)
        openedSources.removeValue(for: bookID)
        openingSources[bookID] = nil
        outlines.removeValue(for: bookID)
    }

    /// `dropCaches` for a book whose stored text is another (imported, re-imported) or gone
    /// (deleted), and with it the rules left out of the book: a rule that was too slow for
    /// the old text is tried on the new one. Their file went with the book's old directory.
    func forgetBook(_ bookID: String) {
        dropCaches(ofBook: bookID)
        stalled[bookID] = nil
    }
}

extension BookFormat {
    /// Chapters of books of this format can have pictures, read from the stored source.
    var hasResources: Bool {
        switch self {
        case .epub, .mobi, .azw3, .fb2, .docx, .html, .markdown: true
        case .txt, .rtf, .pdf: false
        }
    }
}
