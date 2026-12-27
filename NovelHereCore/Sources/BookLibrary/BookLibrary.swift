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
/// `shownChapter` / `displayChapter` and `resource`. The book list itself is observed in Storage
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
/// - **Shown text** (decision 121) is the stored chapter with the book's enabled text
///   ("显示 + 朗读") rules applied (`TextReplacer`), served with its `OffsetMap` to the
///   stored text (`shownChapter`); the reader shows it and `chapter` prepares from the same
///   one. Nothing stored changes: the outline, the hashes and every persisted position stay
///   in stored coordinates. The replacer never runs on the actor: a chapter is replaced in
///   a task of its own, shared by the requests that wait for it, and kept (up to
///   `shownBudgetBytes`) only when the rules it was made with are still the ones in effect
///   (`shownGeneration(ofBook:)`). A book without text rules is served as stored, with
///   nothing kept. Every rule is applied in full, however long it takes: there is no time
///   limit, and whoever asked for the chapter waits. A chapter still being replaced when
///   its book's rules or stored text change is given up, its matching stopped, and made
///   again (`dropShownText`); changing the rules never waits for a chapter, so a rule that
///   does not end can always be switched off. A chapter that nobody waits for any more
///   (every request for it was canceled) is given up too. At most `concurrentReplacements`
///   chapters are replaced at once, and a chapter being replaced gives its slot to one that
///   a more urgent request waits for, or to a book that holds none while its own holds
///   several (`ReplacementSlots`, `ChapterUrgency`): it is replaced again afterwards, and
///   its requests wait through that.
/// - **TTS text** is `PreparedChapter.pipeline(rules:bookID:)` over the shown sentences (the
///   frozen built-in rules, then the book's and the global pronunciation rules). The rules
///   come from `ReplacementRuleSource`, are loaded once and kept until `rulesChanged`; when
///   they cannot be loaded no chapter is served (`.storage`), never one with the built-in
///   rules alone, whose other text would mean other hashes and audio bought again. The
///   pipeline never runs on the actor either: a chapter is prepared in a task of its own,
///   shared by the requests that wait for it, and kept only when what it was made from is
///   still in effect (`preparedGeneration(ofBook:)`). A regex pronunciation has no time
///   limit, as a text rule has none: a chapter still being prepared when its book's rules
///   or text change is given up, its matching stopped, and prepared again
///   (`dropPreparedChapters`), and so is one that nobody waits for any more. At most
///   `concurrentPreparations` chapters are prepared under a regex pronunciation at once, in
///   slots of their own (`preparationSlots`), so that none of them keeps the reader's page
///   waiting; they give way to one another as the chapters being replaced do.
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
    /// Shown chapters kept in memory (those a text rule changed; the others are the stored
    /// text itself).
    static let shownBudgetBytes = 8 << 20
    /// How many chapters are replaced at once (`ReplacementSlots`): what three quarters of
    /// the cores leave beside `defaultConcurrentPreparations`, so that rules that do not
    /// end leave a quarter of the cores to everything else.
    public static let defaultConcurrentReplacements = slotCounts(cores: ProcessInfo.processInfo.activeProcessorCount).replacements
    /// How many chapters are prepared under a regex pronunciation at once
    /// (`preparationSlots`): a quarter of the cores. Nil with fewer than three cores, where
    /// two counts would take them all: such chapters then take their turn in the text
    /// rules' slots.
    public static let defaultConcurrentPreparations: Int? = slotCounts(cores: ProcessInfo.processInfo.activeProcessorCount).preparations

    /// The two counts for a device of `cores` cores. Together they are three quarters of
    /// the cores at most: runaway rules of both kinds, and the editor's count beside them,
    /// leave a thread to the library's actor and the rule change.
    ///
    /// From six cores on (every iPhone since 2017) each kind has two slots at least, taken
    /// from the text rules' where a quarter of the cores is one: with a single slot a book
    /// whose rule does not end keeps the other books that are as urgent waiting, and with
    /// two it cannot (`ReplacementSlots`, the rule for books). So 2 and 2 on six cores, 4
    /// and 2 on eight.
    static func slotCounts(cores: Int) -> (replacements: Int, preparations: Int?) {
        guard cores >= 3 else { return (max(1, cores / 2), nil) }
        let preparations = cores >= 6 ? max(2, cores / 4) : 1
        return (max(1, cores * 3 / 4 - preparations), preparations)
    }

    let root: URL
    let catalog: any BookCatalog
    let rules: any ReplacementRuleSource
    let audio: any BookAudioRemoving
    let dates: any DateSource
    let cacheBudgetBytes: Int
    nonisolated let replacementSlots: ReplacementSlots
    /// The slots of chapters prepared under a regex pronunciation, which may not end
    /// either. They are not the text rules' (`replacementSlots`), unless there are too few
    /// cores for two counts: playback, planning and a download each wait for a chapter of
    /// their own, and held by a runaway pronunciation they would keep every one of those
    /// slots, and with them the reader's page of any book with a text rule, which no
    /// pronunciation applies to.
    nonisolated let preparationSlots: ReplacementSlots
    let layout: LibraryLayout
    let broadcaster = StreamBroadcaster<BookTextChange>()
    let sourceHashes = SourceHashIndex()

    var preparedChapters: RecentlyUsed<ChapterKey, PreparedChapter>
    var mappedTexts = RecentlyUsed<String, Data>(budget: BookLibrary.mappedBookLimit)
    var openedSources = RecentlyUsed<String, any BookSource>(budget: BookLibrary.openedSourceLimit)
    /// Sources being opened for `resource(bookID:named:)`, by book; `dropCaches` removes a
    /// book's, so that a source opened across it is not kept.
    var openingSources: [String: Task<(any BookSource)?, Never>] = [:]
    var detectedPDFContents = RecentlyUsed<String, [TOCEntry]>(budget: 4)
    var outlines = RecentlyUsed<String, (outline: BookOutline, automatic: Bool)>(budget: BookLibrary.outlineLimit)
    /// Every rule, as `ReplacementRuleSource` last returned them; nil until loaded and after
    /// `rulesChanged`.
    var loadedRules: [ReplacementRule]?
    /// Counts `rulesChanged` calls, so that rules loaded across one are loaded again.
    var rulesGeneration = 0
    /// True from a `rulesChanged` whose load failed, which took away rules that chapters had
    /// been served under, until rules are loaded again: that load is announced as
    /// `.textChanged(nil)` whoever makes it, since what the readers still hold is of the
    /// rules before (decision 121).
    var rulesLost = false
    /// The last `rulesChanged` still at work, each waiting for the one before it; and how
    /// many have not finished. Rule changes are applied one at a time, in the order asked.
    var ruleChange: Task<Void, Never>?
    var pendingRuleChanges = 0

    /// Chapters a text rule changed, as shown (decision 121).
    var shownChapters = RecentlyUsed<ChapterKey, ServedChapter>(budget: BookLibrary.shownBudgetBytes)
    /// Chapters being replaced off the actor, each of its book's shown generation now and
    /// with somebody waiting: a new generation of the book gives them up (`dropShownText`),
    /// and so does the last waiter leaving.
    var showing = ChapterFlights<ServedChapter>()
    /// `shownGeneration(ofBook:)`: the changes that named one book, and those of every book.
    var shownGenerations: [String: Int] = [:]
    var shownGenerationOfAll = 0
    /// The compiled text rules of the books asked for since the rules were last loaded.
    var replacers: [String: TextReplacer] = [:]
    /// For tests: awaited off the actor before a chapter is replaced, to hold a replacement
    /// in flight.
    var beforeReplacing: (@Sendable (ChapterKey) async -> Void)?

    /// Chapters being prepared off the actor (split into sentences, the pronunciations
    /// applied), each of its book's prepared generation now and with somebody waiting: a new
    /// generation gives them up (`dropPreparedChapters`), and so does the last waiter
    /// leaving.
    var preparing = ChapterFlights<PreparedChapter>()
    /// `preparedGeneration(ofBook:)`: the changes that named one book, and those of every book.
    var preparedGenerations: [String: Int] = [:]
    var preparedGenerationOfAll = 0
    /// For tests: awaited off the actor before a chapter is prepared, to hold it in flight.
    var beforePreparing: (@Sendable (ChapterKey) async -> Void)?

    /// - Parameters:
    ///   - root: `Application Support/Books`, created when missing. Backed up (PLAN 11).
    ///   - dates: stamps `BookRecord.importedAt`.
    ///   - concurrentReplacements: see `defaultConcurrentReplacements`.
    ///   - concurrentPreparations: see `defaultConcurrentPreparations`; nil shares the
    ///     slots of `concurrentReplacements`.
    public init(
        root: URL, catalog: any BookCatalog, rules: any ReplacementRuleSource, audio: any BookAudioRemoving,
        dates: any DateSource, cacheBudgetBytes: Int = BookLibrary.defaultCacheBudgetBytes,
        concurrentReplacements: Int = BookLibrary.defaultConcurrentReplacements,
        concurrentPreparations: Int? = BookLibrary.defaultConcurrentPreparations
    ) {
        self.root = root
        self.catalog = catalog
        self.rules = rules
        self.audio = audio
        self.dates = dates
        self.cacheBudgetBytes = cacheBudgetBytes
        let replacementSlots = ReplacementSlots(concurrentReplacements)
        self.replacementSlots = replacementSlots
        preparationSlots = concurrentPreparations.map { ReplacementSlots($0) } ?? replacementSlots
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
            bookIDs = try catalog.bookIDs()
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
        let source: OpenedSource
        if let settings = try options.scan?.validatedSettings(hash: facts.sha256, progress: progress) {
            source = try await OpenedSource.scan(url, title: options.title, settings: settings)
        } else {
            source = try OpenedSource.open(
                url, as: facts.format, title: options.title, txtEncoding: options.txtEncoding,
                chapterRules: options.chapterRules, offerRecognition: options.scan == nil)
        }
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

    /// One chapter as the reader shows it: the shown text (the stored text with the book's
    /// text replacements applied, decision 121), its style runs and attachments. It is
    /// `shownChapter(bookID:index:).content`; whoever holds positions takes the shown chapter
    /// with its map instead. Like `chapter`, it needs the user's rules (`.storage` when they
    /// cannot be loaded).
    public func displayChapter(bookID: String, index: Int) async throws(BookTextError) -> ChapterContent {
        try await shownChapter(bookID: bookID, index: index).content
    }

    /// One chapter as the importer stored it, whatever the rules: what persisted positions
    /// point into, and what a change of rules is priced from (the facade prepares it under
    /// the rules in effect and under the proposed ones).
    public func storedContent(bookID: String, index: Int) throws(BookTextError) -> ChapterContent {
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

    // MARK: - BookTextSource

    public func outline(bookID: String) async throws(BookTextError) -> BookOutline {
        let key = PDFContentsPreference.key(bookID)
        if let kept = outlines.value(for: bookID),
           kept.outline.format != .pdf || kept.automatic == UserDefaults.standard.bool(forKey: key) {
            return kept.outline
        }
        let book: BookRecord?
        let chapters: [ChapterSummary]
        do {
            book = try catalog.book(id: bookID)
            chapters = book == nil ? [] : try catalog.chapterSummaries(bookID: bookID)
        } catch {
            throw .storage
        }
        guard let book else { throw .unknownBook }
        var outline = BookOutline(book, chapters: chapters)
        let automatic = book.format == .pdf && UserDefaults.standard.bool(forKey: key)
        if book.format == .pdf {
            let embedded = await hasPDFBookmarks(book)
            if embedded ? automatic : needsLegacyLinking(book) {
                guard let entries = try? await automaticContents(for: book, onlyLinked: !embedded) else { return outline }
                outline.toc = entries
            }
            if !embedded || outline.toc != book.toc {
                outline.pdfNavigation = PDFNavigation(outline.toc)
            }
            // Import, deletion and preference changes can all happen across the awaits.
            guard (try? catalog.book(id: bookID)) == book, automatic == UserDefaults.standard.bool(forKey: key)
            else { return outline }
        }
        outlines.insert((outline, automatic), for: bookID, cost: 1)
        return outline
    }

    /// The pipeline never runs here, as the replacer does not (`servedChapter`): a
    /// pronunciation rule that is a regex has no time limit either (decision 121), and one
    /// that backtracks without end on a single sentence would hold the actor, and with it
    /// the very rule change that switches it off. The shown chapter and the rules are taken
    /// on the actor, the chapter is split and its pronunciations applied in a task of its
    /// own that every request for it meanwhile waits for, and the result is used only if
    /// the book's prepared generation is still the one it started in. Otherwise its rules or
    /// its text changed meanwhile: the task was canceled then (`dropPreparedChapters`),
    /// which stops its matching, and the chapter is prepared again under what holds now.
    ///
    /// The ways out of a rule that does not end are those of `servedChapter`: changing the
    /// rules, which never waits for a chapter; and no longer asking, since a request whose
    /// task is canceled while it waits throws `.replacementsUnfinished` at once, and a
    /// chapter no request waits for any more is given up. The coordinator and the scheduler
    /// read in tasks of their own and stop waiting after a grace, so neither is held.
    ///
    /// As a person waits for it (`.interactive`): the request of a caller that did not say.
    public func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter {
        try await chapter(bookID: bookID, index: index, urgency: .interactive)
    }

    /// `chapter(bookID:index:)` for a request that says who waits (`ChapterUrgency`): a
    /// download's chapter that a runaway rule holds gives its slot, of the text rules or of
    /// the pronunciations, to the chapter playback or the reader waits for, and is made
    /// again afterwards while its request goes on waiting (`ReplacementSlots`).
    public func chapter(
        bookID: String, index: Int, urgency: ChapterUrgency
    ) async throws(BookTextError) -> PreparedChapter {
        let key = ChapterKey(bookID: bookID, chapterIndex: index)
        while true {
            if let cached = preparedChapters.value(for: key) { return cached }
            let served = try await servedChapter(bookID: bookID, index: index, keeping: true, urgency: urgency)
            // From here to the wait for the flight nothing suspends. Another request may
            // have prepared the chapter meanwhile.
            if let cached = preparedChapters.value(for: key) { return cached }
            // The shown text and the rules must be the ones in effect now: a chapter
            // replaced under rules that changed since is made again, not prepared.
            guard served.generation == shownGeneration(ofBook: bookID), let rules = loadedRules else { continue }
            let generation = preparedGeneration(ofBook: bookID)
            let flightID: Int
            // A flight still listed is of this generation: the others went with theirs.
            if let current = preparing[key] {
                flightID = current.id
            } else {
                // Nobody waits for the answer: nothing is started for it.
                guard !Task.isCancelled else { throw .replacementsUnfinished }
                flightID = preparing.nextFlightID()
                let shown = served.chapter
                let hold = beforePreparing
                let slots = preparationSlots
                let claim = slots.claim(bookID: bookID, urgency: urgency)
                let priority = Task.currentPriority
                let task = Task.detached(priority: priority) { [weak self] in
                    await hold?(key)
                    let pipeline = PreparedChapter.pipeline(rules: rules, bookID: bookID)
                    let prepare = { @Sendable () -> PreparedChapter? in
                        try? PreparedChapter.preparedUnlessCancelled(
                            bookID: bookID, index: index, shown: shown.shown, textHash: shown.textHash, pipeline: pipeline)
                    }
                    // Only a regex may fail to end: the chapters of a book without one are
                    // not made to wait behind those that such a rule holds up. In a slot,
                    // it is all of the chapter or nothing: a turn that was stopped for a
                    // more urgent chapter leaves nothing behind and starts over.
                    let chapter = pipeline.hasRegexPronunciations
                        ? await slots.run(claim, priority: priority, prepare) : prepare()
                    slots.retire(claim)
                    await self?.landed(chapter, flight: flightID, key: key)
                }
                preparing.start(flightID, key: key, task: task, slots: slots, claim: claim, urgency: urgency)
            }
            switch await flightEnd(flightID, key: key, urgency: urgency, of: PreparedChapter.self) {
            case .left:
                throw .replacementsUnfinished
            case .givenUp:
                continue
            case .made(let chapter):
                // The generation may have ended between the landing and this turn.
                guard generation == preparedGeneration(ofBook: bookID) else { continue }
                preparedChapters.insert(chapter, for: key, cost: PreparedChapterCost.bytes(of: chapter))
                return chapter
            }
        }
    }

    public func changes() -> AsyncStream<BookTextChange> {
        broadcaster.subscribe()
    }
}
