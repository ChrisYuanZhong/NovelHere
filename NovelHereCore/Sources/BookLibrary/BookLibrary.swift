import CoreModel
import EPUBImport
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning
import TXTImport

/// The library (PLAN 2, 4.1-4.4, 4.8, 4.9, 11): imports books of every format it reads (TXT,
/// EPUB, MOBI/AZW3, PDF, FB2, DOCX, RTF, HTML, Markdown) into the internal model,
/// serves chapter text one chapter at a time with its sentences and TTS text, and deletes
/// books in the order the contracts require.
///
/// One per process, made by the `Listening` facade with `Application Support/Books` as its
/// root. Called by the facade (import, re-import, delete, covers, rule changes), by the
/// scheduler and the coordinator through `BookTextSource`, and by the reader through
/// `displayChapter` and `resource`. The book list itself is observed in Storage
/// (`BookRepository.observeBooks`).
///
/// Invariants:
/// - **A book exists once its rows do.** Its files are written first (into a staging
///   directory, synced, moved to `<bookID>/`), then its `BookRecord` and every
///   `ChapterRecord` in one `BookCatalog.insert`. A failed or canceled import leaves no
///   row and no book directory (an emptied `importing/` stays until the next launch). The
///   stored text is frozen (see `BookCatalog`): nothing here
///   rewrites `text.utf8` of a book that exists, a re-import writes a new directory.
/// - **Imports do not block serving.** Conversion runs off the actor (`importBook` and
///   `reimport` are `@concurrent`); chapter requests from playback are answered meanwhile.
///   Only the last step runs on the actor, without suspending: for an import the duplicate
///   check again, a rename and `insert`, so that two imports of one file cannot both
///   insert; for a re-import two renames and `replaceContents`, so that no request sees the
///   rows of one version with the files of the other.
/// - **Bounded memory.** Prepared chapters are cached least recently used first, up to
///   `cacheBudgetBytes` of text, sentences and TTS text together (`PreparedChapterCost`);
///   a chapter over the whole budget (a single-file EPUB's) is kept alone rather than made
///   again for every request. The text files of the `mappedBookLimit` most recently read
///   books are memory-mapped, not read into memory. A chapter is converted from the mapped
///   file on every cache miss and checked against its hash
///   (`ChapterRecord.content(inTextFile:)`).
/// - **Outlines** of the `outlineLimit` most recently asked books are kept: a running
///   download asks for them once per stored piece. Book and chapter rows change only here
///   (import, re-import, restyle, delete), and each of those drops the book's.
/// - **TTS text** is `PreparedChapter.pipeline(rules:bookID:)` over the user's rules from
///   `ReplacementRuleSource` (the frozen built-in rules, then the book's and the global
///   rules; "显示 + 朗读" rules apply to TTS text only, the display text being frozen). The
///   rules are loaded once and kept until `rulesChanged`; when they cannot be loaded no
///   chapter is served (`.storage`), never one with the built-in rules alone, whose other
///   TTS text would mean other hashes and audio bought again.
/// - **Deleting** is `BookAudioRemoving.removeAudio(ofBook:)`, then
///   `BookCatalog.deleteBook`, then the directory, then `BookTextChange.bookRemoved`. The
///   caller has stopped playback and scheduling for the book before (`SynthesisScheduling
///   .forgetBook`).
public actor BookLibrary: BookTextSource {
    /// Text and sentences of prepared chapters kept in memory.
    public static let defaultCacheBudgetBytes = 32 << 20
    /// Books whose `text.utf8` stays mapped: the one playing, the one read, the next.
    static let mappedBookLimit = 4
    /// Books whose source stays open for `resource(bookID:named:)`.
    static let openedSourceLimit = 2
    /// Books whose outline is kept.
    static let outlineLimit = 8

    let root: URL
    let catalog: any BookCatalog
    let rules: any ReplacementRuleSource
    let audio: any BookAudioRemoving
    let dates: any DateSource
    let cacheBudgetBytes: Int
    let layout: LibraryLayout
    let broadcaster = StreamBroadcaster<BookTextChange>()
    let sourceHashes = SourceHashIndex()

    var preparedChapters: RecentlyUsed<ChapterKey, PreparedChapter>
    var mappedTexts = RecentlyUsed<String, Data>(budget: BookLibrary.mappedBookLimit)
    var openedSources = RecentlyUsed<String, any BookSource>(budget: BookLibrary.openedSourceLimit)
    /// Sources being opened for `resource(bookID:named:)`, by book; `dropCaches` removes a
    /// book's, so that a source opened across it is not kept.
    var openingSources: [String: Task<(any BookSource)?, Never>] = [:]
    var outlines = RecentlyUsed<String, BookOutline>(budget: BookLibrary.outlineLimit)
    /// Every rule, as `ReplacementRuleSource` last returned them; nil until loaded and after
    /// `rulesChanged`.
    var loadedRules: [ReplacementRule]?
    /// Counts `rulesChanged` calls, so that rules loaded across one are loaded again.
    var rulesGeneration = 0

    /// - Parameters:
    ///   - root: `Application Support/Books`, created when missing. Backed up (PLAN 11).
    ///   - dates: stamps `BookRecord.importedAt`.
    public init(
        root: URL, catalog: any BookCatalog, rules: any ReplacementRuleSource, audio: any BookAudioRemoving,
        dates: any DateSource, cacheBudgetBytes: Int = BookLibrary.defaultCacheBudgetBytes
    ) {
        self.root = root
        self.catalog = catalog
        self.rules = rules
        self.audio = audio
        self.dates = dates
        self.cacheBudgetBytes = cacheBudgetBytes
        layout = LibraryLayout(root: root)
        preparedChapters = RecentlyUsed(budget: cacheBudgetBytes)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - Launch

    /// Removes every directory under the root that no book row stands for (an import that
    /// was killed, a delete that stopped after the rows went) and the staging directory,
    /// after putting back the directory of a book whose re-import was killed before its rows
    /// were replaced. Called once at launch, before the first import. Returns how many went
    /// (book directories and staged imports). When the catalog cannot be read nothing is
    /// removed.
    @discardableResult
    public func removeOrphanedDirectories() -> Int {
        let bookIDs: Set<String>
        do {
            bookIDs = Set(try catalog.books().map(\.id))
        } catch {
            return 0
        }
        var removed = repairInterruptedReplacements(of: bookIDs)
        for name in LibraryFiles.subdirectories(of: root)
        where name != BookFiles.stagingDirectoryName && !bookIDs.contains(name) {
            LibraryFiles.remove(layout.directory(ofBook: name))
            removed += 1
        }
        return removed
    }

    // MARK: - Import

    /// Imports a book file (PLAN 4.1-4.4, 4.8, 4.9): copies it into a new book directory,
    /// converts every chapter (`OpenedSource`: `TXTBook`, `EPUBBook`, `MOBIBook`, `PDFBook`,
    /// ...), writes `text.utf8`, the cover and the source hash, then inserts the rows.
    ///
    /// - The size is checked before the file is read, then against its format's own limit
    ///   (`.tooLarge`); an FB2 book whose markup is over what its importer parses is
    ///   `.tooLarge` too.
    /// - The format is told by the content (`SourceInspection.format(of:)`), the name only
    ///   where the content cannot tell (Markdown, HTML fragments); Topaz, KFX, PalmDOC and
    ///   old Word files are `.unsupportedFormat`, a file named as a binary format that holds
    ///   none is `.corrupt`, and anything else is read as TXT.
    /// - A file whose SHA-256 equals the source of a book in the library is not imported
    ///   again: `.duplicate(of:)` that book. Checked before converting and again when the
    ///   rows are inserted, so that of two imports of one file running at once (a double
    ///   tap, the same file shared twice) one is `.imported` and the other `.duplicate(of:)`
    ///   it.
    /// - EPUB, MOBI/AZW3 and a PDF under a DRM scheme's security handler: DRM is refused
    ///   before anything is converted (`.drmProtected`); a PDF or Word document encrypted
    ///   with a password is `.passwordProtected`, a PDF of scanned pages `.scannedPDF`. The
    ///   cover named by `BookMetadata.coverResource` is stored as `cover.<ext>`; front
    ///   matter keeps its flag (`ChapterContent.isFrontMatter`).
    /// - TXT: `BookRecord.sourceEncoding` is the IANA name of the encoding used;
    ///   `.imported`'s `TXTDecoding` says whether it was guessed and bytes were replaced.
    ///   Markdown: it is the encoding `options.txtEncoding` picked, if any.
    /// - A book whose every chapter is empty is `.noText`; a chapter that cannot be
    ///   converted fails the import (`.corrupt`).
    /// - `progress` is called from the importing task, in order, ending with `.finished`.
    /// - Canceling the calling task stops the import between chapters with `.canceled`
    ///   and removes what it wrote.
    @concurrent
    public nonisolated func importBook(
        from url: URL, options: BookImportOptions = BookImportOptions(),
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws(BookImportFailure) -> ImportResult {
        progress(ImportProgress(stage: .reading))
        let facts = try SourceInspection.inspect(url, limits: options)
        if let existing = try book(withSourceHash: facts.sha256) {
            progress(ImportProgress(stage: .finished))
            return .duplicate(of: existing)
        }
        try Self.checkCancellation()
        let source = try OpenedSource.open(
            url, as: facts.format, title: options.title, txtEncoding: options.txtEncoding,
            chapterRules: options.chapterRules)
        let bookID = UUID().uuidString
        let staged = try BookStaging(layout: layout, progress: progress)
            .stage(source, bookID: bookID, copying: url, sourceHash: facts.sha256)
        let book = record(of: source, staged: staged, bookID: bookID)
        let duplicate = try await commitImport(
            of: book, chapters: staged.chapters, from: staged.directory, sourceHash: facts.sha256)
        progress(ImportProgress(stage: .finished, convertedChapters: book.chapterCount, chapterCount: book.chapterCount))
        return duplicate.map { .duplicate(of: $0) } ?? .imported(book, txtDecoding: source.txtDecoding)
    }

    /// Re-imports a book in place (PLAN 2: "re-import of an updated file keeps position and
    /// audio"): the same book id, new files, `BookCatalog.replaceContents`. With `url` nil
    /// the stored source is converted again (another TXT encoding or chapter rules). The
    /// old directory goes only after the rows were replaced; then `.bookReplaced`.
    ///
    /// - The title stays the book's unless `options.title` gives one (the stored source's
    ///   file name is not the book's name).
    /// - TXT and Markdown from the stored source: decoded with `options.txtEncoding`, else
    ///   with the encoding of the import (`BookRecord.sourceEncoding`); a new file is
    ///   detected again.
    /// - `importedAt` is the time of this re-import for a new file; from the stored source
    ///   the book keeps its import date (and so its place on the shelf).
    /// - No duplicate check. A book that does not exist, or that is deleted while it is
    ///   converted, is `.unknownBook`.
    ///
    /// Positions, bookmarks and audio stay with the id and follow their chapter: a chapter
    /// found again under another index (a preface added in front, a chapter removed) takes
    /// them along in the transaction that replaces the rows (`ChapterMoves`). Audio stays
    /// valid sentence by sentence through its TTS-text hashes; a position whose chapter
    /// text hash changed is the reader's and the coordinator's to re-anchor. Chapters split
    /// anew (other TXT chapter rules) are found again only where their text is unchanged.
    @concurrent
    public nonisolated func reimport(
        bookID: String, from url: URL? = nil, options: BookImportOptions = BookImportOptions(),
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws(BookImportFailure) -> BookRecord {
        let existing: BookRecord?
        do {
            existing = try catalog.book(id: bookID)
        } catch {
            throw .storage
        }
        guard let existing else { throw .unknownBook }
        progress(ImportProgress(stage: .reading))
        let sourceURL = url ?? layout.directory(ofBook: bookID).appendingPathComponent(existing.sourceFileName)
        let facts = try SourceInspection.inspect(sourceURL, limits: options)
        try Self.checkCancellation()
        let storedEncoding = url == nil ? existing.sourceEncoding.flatMap(TextEncodings.encoding(ianaName:)) : nil
        let source = try OpenedSource.open(
            sourceURL, as: facts.format, title: options.title ?? existing.metadata.title,
            txtEncoding: options.txtEncoding ?? storedEncoding, chapterRules: options.chapterRules)
        let staged = try BookStaging(layout: layout, progress: progress)
            .stage(source, bookID: bookID, copying: sourceURL, sourceHash: facts.sha256)
        var book = record(of: source, staged: staged, bookID: bookID)
        if url == nil {
            // Decoded again from the stored file, not imported anew: the book keeps its
            // place on the shelf (ordered by import date) and its Imported date.
            book.importedAt = existing.importedAt
        }
        try await commitReplacement(of: book, chapters: staged.chapters, from: staged.directory, sourceHash: facts.sha256)
        progress(ImportProgress(stage: .finished, convertedChapters: book.chapterCount, chapterCount: book.chapterCount))
        return book
    }

    // MARK: - Deleting

    /// Deletes a book: its audio (`BookAudioRemoving`), its rows, its directory, in that
    /// order, then drops it from the caches and sends `.bookRemoved`. Deleting a book that
    /// does not exist is not an error. A directory that cannot be removed is left to
    /// `removeOrphanedDirectories()` (it has no row any more).
    public func deleteBook(id: String) async throws(BookDeletionFailure) {
        do {
            try await audio.removeAudio(ofBook: id)
        } catch {
            throw .audio
        }
        do {
            try catalog.deleteBook(id: id)
        } catch {
            throw .catalog
        }
        sourceHashes.remove(bookID: id)
        if BookFiles.isPlainName(id) {
            LibraryFiles.remove(layout.directory(ofBook: id))
        }
        dropCaches(ofBook: id)
        broadcaster.yield(.bookRemoved(bookID: id))
    }

    // MARK: - Reading

    /// The stored cover image of a book, nil when it has none.
    public nonisolated func coverImageURL(bookID: String) -> URL? {
        guard BookFiles.isPlainName(bookID) else { return nil }
        let directory = layout.directory(ofBook: bookID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted()
            .first { name in
                let file = name as NSString
                return file.deletingPathExtension == BookFiles.coverBaseName && !file.pathExtension.isEmpty
            }
            .map { directory.appendingPathComponent($0) }
    }

    /// The copy of the file the book was imported from, as the library keeps it (for the
    /// size in a book's details), so the app need not know the library's layout. Nil when
    /// the record's names cannot be a file of the library or the file is not there.
    public nonisolated func sourceFileURL(of book: BookRecord) -> URL? {
        guard BookFiles.isPlainName(book.id), BookFiles.isPlainName(book.sourceFileName) else { return nil }
        let url = layout.directory(ofBook: book.id).appendingPathComponent(book.sourceFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// One chapter as the reader shows it: display text, style runs, attachments.
    public func displayChapter(bookID: String, index: Int) throws(BookTextError) -> ChapterContent {
        try storedChapter(bookID: bookID, index: index).content
    }

    /// Bytes of a resource of the book (an image named by an attachment), read from the
    /// stored source. A resource the book does not have and a book of a format without
    /// any (TXT, RTF, PDF) are `.resourceNotFound`; a stored source that cannot be opened
    /// is `.textUnavailable`. Neither opening the book nor reading the picture blocks the
    /// actor, so that playback's chapter requests do not wait for them.
    @concurrent
    public nonisolated func resource(bookID: String, named name: String) async throws(BookTextError) -> Data {
        let book = try await openedSource(ofBook: bookID)
        do {
            return try book.resource(named: name)
        } catch {
            throw .resourceNotFound
        }
    }

    /// The replacement rules changed (the facade calls this after saving a rule): the TTS
    /// text of the book's chapters (nil: of every book) is prepared again on next use, and
    /// `.rulesChanged` is sent.
    public func rulesChanged(bookID: String?) {
        loadedRules = nil
        rulesGeneration += 1
        if let bookID {
            preparedChapters.removeAll { $0.bookID == bookID }
        } else {
            preparedChapters.removeAll { _ in true }
        }
        broadcaster.yield(.rulesChanged(bookID: bookID))
    }

    // MARK: - BookTextSource

    public func outline(bookID: String) async throws(BookTextError) -> BookOutline {
        if let kept = outlines.value(for: bookID) { return kept }
        let book: BookRecord?
        let chapters: [ChapterRecord]
        do {
            book = try catalog.book(id: bookID)
            chapters = book == nil ? [] : try catalog.chapters(bookID: bookID)
        } catch {
            throw .storage
        }
        guard let book else { throw .unknownBook }
        let outline = BookOutline(book, chapters: chapters)
        outlines.insert(outline, for: bookID, cost: 1)
        return outline
    }

    public func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter {
        let key = ChapterKey(bookID: bookID, chapterIndex: index)
        if let cached = preparedChapters.value(for: key) { return cached }
        let rules = try await currentRules()
        // Another request may have prepared it while the rules were loading.
        if let cached = preparedChapters.value(for: key) { return cached }
        let stored = try storedChapter(bookID: bookID, index: index)
        let chapter = PreparedChapter(
            bookID: bookID, index: index, content: stored.content, textHash: stored.record.textHash,
            pipeline: PreparedChapter.pipeline(rules: rules, bookID: bookID))
        preparedChapters.insert(chapter, for: key, cost: PreparedChapterCost.bytes(of: chapter))
        return chapter
    }

    public func changes() -> AsyncStream<BookTextChange> {
        broadcaster.subscribe()
    }
}
