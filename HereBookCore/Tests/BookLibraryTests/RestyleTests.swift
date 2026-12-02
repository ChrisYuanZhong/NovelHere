import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import BookLibrary

/// The launch's restyle (decision 70): books imported before the book's own formatting was
/// kept get the runs today's importers make, from their kept sources, and nothing else of
/// them changes.
@Suite struct RestyleTests {
    // MARK: - Runs come back

    /// An EPUB whose rows lost their runs (as a book imported before decision 70 has none of
    /// its formatting) gets them back from its source; its text, record, positions,
    /// bookmarks and audio rows stay as they were.
    @Test func anOldBookGetsItsRunsBackAndNothingElseChanges() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let imported = try fixture.database.books.chapters(bookID: book.id)
        #expect(imported.contains { $0.styleRuns.contains { $0.kind == .emphasis } })
        #expect(imported.contains { $0.styleRuns.contains { $0.kind == .strong } })
        let old = try StyledEPUB.makeOld(fixture, book)
        let texts = try await StyledEPUB.texts(fixture.library, book)
        let textFile = try Data(contentsOf: BookFiles.textFile(in: fixture.directory(of: book.id)))
        let rows = try await StyledEPUB.rowsPointingInto(book, fixture.database)

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

        #expect(summary.books == 1)
        let stripped = imported.filter { $0.styleRuns != old.chapters[$0.index].styleRuns }.count
        #expect(stripped > 0)
        #expect(summary.chapters == stripped)
        #expect(summary.keptChapters == 0 && summary.failedBooks == 0 && !summary.wasCanceled)
        #expect(diagnostics.events.isEmpty)
        #expect(try fixture.database.books.book(id: book.id) == book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == imported)
        #expect(try await StyledEPUB.texts(fixture.library, book) == texts)
        #expect(try Data(contentsOf: BookFiles.textFile(in: fixture.directory(of: book.id))) == textFile)
        #expect(try await StyledEPUB.rowsPointingInto(book, fixture.database) == rows)
        // The reader's next chapter has them.
        let shown = try await fixture.library.displayChapter(bookID: book.id, index: StyledEPUB.styledIndex)
        #expect(shown.styleRuns == imported[StyledEPUB.styledIndex].styleRuns)
    }

    /// The restyle drops the book's prepared chapters, and they are made again the same:
    /// listening's sentences and title sentences do not move under it.
    @Test func preparedChaptersAreDroppedAndComeBackTheSame() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        _ = try StyledEPUB.makeOld(fixture, book)
        let before = try await fixture.library.chapter(bookID: book.id, index: StyledEPUB.styledIndex)
        #expect(await fixture.library.preparedChapters.keys.contains { $0.bookID == book.id })

        _ = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        #expect(await !fixture.library.preparedChapters.keys.contains { $0.bookID == book.id })
        let after = try await fixture.library.chapter(bookID: book.id, index: StyledEPUB.styledIndex)
        #expect(after.text == before.text)
        #expect(after.sentences == before.sentences)
        #expect(after.titleSentences == before.titleSentences)
        #expect(!after.titleSentences.isEmpty)
    }

    /// A book restyled is at the current version and is not done again; nor is one
    /// imported now.
    @Test func aBookAtTheCurrentVersionIsLeftAlone() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        #expect(book.styleVersion == BookLibrary.currentStyleVersion)
        #expect(await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics()) == BookLibrary.RestyleSummary())

        _ = try StyledEPUB.makeOld(fixture, book)
        #expect(await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics()).books == 1)
        #expect(await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics()) == BookLibrary.RestyleSummary())
    }

    /// TXT has none of the book's formatting: an old TXT book takes the version, and its
    /// rows stay as they are.
    @Test func anOldTXTBookOnlyTakesTheVersion() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(try fixture.write(try SampleText.data(SampleText.simplified, .utf8), named: "a.txt"))
        let chapters = try fixture.database.books.chapters(bookID: book.id)
        var old = book
        old.styleVersion = 0
        try fixture.database.books.replaceContents(of: old, chapters: chapters)
        // Its source is not read.
        try FileManager.default.removeItem(at: fixture.directory(of: book.id).appendingPathComponent(book.sourceFileName))

        let summary = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        #expect(summary.books == 1 && summary.chapters == 0 && summary.failedBooks == 0)
        #expect(try fixture.database.books.book(id: book.id) == book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == chapters)
    }

    // MARK: - What keeps its runs

    /// A chapter the source no longer converts to the stored text keeps its runs, which
    /// point into the stored text; the others get theirs.
    @Test func aChapterWhoseTextChangedKeepsItsRuns() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let imported = try fixture.database.books.chapters(bookID: book.id)
        let old = try StyledEPUB.makeOld(fixture, book)
        // The kept source, edited: one chapter says something else now.
        var edited = StyledEPUB.builder()
        edited.add(StyledEPUB.chapterFile(StyledEPUB.lastNumber), xhtml(StyledEPUB.body(StyledEPUB.lastNumber, changed: true)))
        _ = try edited.write(to: fixture.directory(of: book.id).appendingPathComponent(book.sourceFileName))

        let summary = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        #expect(summary.books == 1)
        #expect(summary.keptChapters == 1)
        let chapters = try fixture.database.books.chapters(bookID: book.id)
        #expect(chapters[StyledEPUB.lastIndex] == old.chapters[StyledEPUB.lastIndex])
        #expect(chapters[StyledEPUB.styledIndex] == imported[StyledEPUB.styledIndex])
        #expect(try fixture.database.books.book(id: book.id)?.styleVersion == BookLibrary.currentStyleVersion)
    }

    /// Headings stay the stored ones (listening's title sentences come from them): a
    /// chapter stored without its heading run gets every other run, and no heading.
    @Test func storedHeadingsStay() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let imported = try fixture.database.books.chapters(bookID: book.id)
        _ = try StyledEPUB.makeOld(fixture, book, strippingHeadingsOf: [StyledEPUB.styledIndex])

        _ = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        let runs = try #require(try fixture.database.books.chapter(bookID: book.id, index: StyledEPUB.styledIndex)).styleRuns
        let expected = imported[StyledEPUB.styledIndex].styleRuns.filter {
            if case .heading = $0.kind { false } else { true }
        }
        #expect(Set(runs) == Set(expected))
        #expect(runs.count == expected.count)
        #expect(!runs.isEmpty)
    }

    @Test func theRunsKeepTheStoredHeadingsInPlaceOfTheConvertedOnes() {
        let text = "第一章\n山路很窄。"
        let storedHeading = ChapterContent.StyleRun(range: 0..<3, kind: .heading(level: 1))
        let convertedHeading = ChapterContent.StyleRun(range: 0..<3, kind: .heading(level: 2))
        let emphasis = ChapterContent.StyleRun(range: 4..<6, kind: .emphasis)
        let centered = ChapterContent.StyleRun(range: 4..<9, kind: .alignment(.center))
        // The same headings: the conversion's runs as they are.
        #expect(BookLibrary.restyledRuns(
            stored: [storedHeading], converted: [storedHeading, centered, emphasis], text: text)
            == [storedHeading, centered, emphasis])
        // Other headings: the stored ones and the rest of the conversion, sorted as a
        // chapter stores its runs (an enclosing run first).
        #expect(BookLibrary.restyledRuns(
            stored: [storedHeading, emphasis], converted: [convertedHeading, emphasis, centered], text: text)
            == [storedHeading, centered, emphasis])
        #expect(BookLibrary.restyledRuns(stored: [], converted: [convertedHeading, emphasis], text: text) == [emphasis])
    }

    // MARK: - Failures

    /// A book whose source is gone, or is no book any more, keeps its rows and is logged
    /// (an errno, no text) once: it takes the current version, so the next launch neither
    /// converts nor logs it again. The other books are restyled.
    @Test func aBookWhoseSourceIsMissingOrNoBookIsLoggedOnceAndKeepsItsRows() async throws {
        let fixture = try LibraryFixture()
        let missing = try await StyledEPUB.importBook(fixture, named: "missing.epub", title: "缺")
        let damaged = try await StyledEPUB.importBook(fixture, named: "damaged.epub", title: "坏")
        let fine = try await StyledEPUB.importBook(fixture, named: "fine.epub", title: "好")
        let oldMissing = try StyledEPUB.makeOld(fixture, missing)
        let oldDamaged = try StyledEPUB.makeOld(fixture, damaged)
        _ = try StyledEPUB.makeOld(fixture, fine)
        try FileManager.default.removeItem(at: fixture.directory(of: missing.id).appendingPathComponent(missing.sourceFileName))
        try Data("not a zip archive".utf8).write(to: fixture.directory(of: damaged.id).appendingPathComponent(damaged.sourceFileName))

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(
            preferring: [missing.id, damaged.id, fine.id], diagnostics: diagnostics)

        #expect(summary.failedBooks == 2)
        #expect(summary.books == 1)
        #expect(diagnostics.events == [
            .storage(StorageDiagnostic(.readFailed, code: Int(ENOENT))),
            .storage(StorageDiagnostic(.readFailed, code: Int(EFTYPE))),
        ])
        for old in [oldMissing, oldDamaged] {
            var current = old.book
            current.styleVersion = BookLibrary.currentStyleVersion
            #expect(try fixture.database.books.book(id: old.book.id) == current)
            #expect(try fixture.database.books.chapters(bookID: old.book.id) == old.chapters)
        }
        #expect(try fixture.database.books.book(id: fine.id)?.styleVersion == BookLibrary.currentStyleVersion)
        // The reader still has the text.
        _ = try await fixture.library.displayChapter(bookID: missing.id, index: StyledEPUB.styledIndex)

        let next = InMemoryDiagnostics()
        #expect(await fixture.relaunched().restyleBooks(diagnostics: next) == BookLibrary.RestyleSummary())
        #expect(next.events.isEmpty)
    }

    /// A source that cannot be read now (an I/O error, no permission) may be readable at
    /// the next launch: the book keeps its old version and is restyled then.
    @Test func aSourceThatCannotBeReadNowIsTriedAgainAtTheNextLaunch() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let old = try StyledEPUB.makeOld(fixture, book)
        let source = fixture.directory(of: book.id).appendingPathComponent(book.sourceFileName)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: source.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path) }

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

        #expect(summary.failedBooks == 1 && summary.books == 0)
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.readFailed, code: Int(EIO)))])
        #expect(try fixture.database.books.book(id: book.id) == old.book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == old.chapters)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        let next = await fixture.relaunched().restyleBooks(diagnostics: InMemoryDiagnostics())
        #expect(next.books == 1 && next.failedBooks == 0)
        #expect(try fixture.database.books.book(id: book.id)?.styleVersion == BookLibrary.currentStyleVersion)
    }

    /// A chapter the source no longer converts (its entry damaged) keeps its runs, as one
    /// whose text changed does; the rest of the book is restyled, and the next launch leaves
    /// it alone.
    @Test func aChapterTheSourceNoLongerConvertsKeepsItsRuns() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let imported = try fixture.database.books.chapters(bookID: book.id)
        let old = try StyledEPUB.makeOld(fixture, book)
        let source = fixture.directory(of: book.id).appendingPathComponent(book.sourceFileName)
        try damagingEntry(named: StyledEPUB.chapterFile(StyledEPUB.lastNumber), in: Data(contentsOf: source)).write(to: source)

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

        #expect(summary.books == 1 && summary.keptChapters == 1 && summary.failedBooks == 0)
        #expect(diagnostics.events.isEmpty)
        let chapters = try fixture.database.books.chapters(bookID: book.id)
        #expect(chapters[StyledEPUB.lastIndex] == old.chapters[StyledEPUB.lastIndex])
        #expect(chapters[StyledEPUB.styledIndex] == imported[StyledEPUB.styledIndex])
        #expect(try fixture.database.books.book(id: book.id)?.styleVersion == BookLibrary.currentStyleVersion)
        #expect(await fixture.relaunched().restyleBooks(diagnostics: InMemoryDiagnostics()) == BookLibrary.RestyleSummary())
    }

    @Test func aWriteThatFailsLeavesTheBookAndIsLogged() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let old = try StyledEPUB.makeOld(fixture, book)
        fixture.catalog.setFailing([.restyle])

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

        #expect(summary.failedBooks == 1 && summary.books == 0)
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.writeFailed))])
        #expect(try fixture.database.books.book(id: book.id) == old.book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == old.chapters)
    }

    @Test func aShelfThatCannotBeReadIsLogged() async throws {
        let fixture = try LibraryFixture()
        fixture.catalog.setFailing([.read])
        let diagnostics = InMemoryDiagnostics()
        #expect(await fixture.library.restyleBooks(diagnostics: diagnostics) == BookLibrary.RestyleSummary())
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.readFailed))])
    }

    // MARK: - Order, cancellation, races

    /// The books asked for first come first, then the shelf's order (newest import first).
    @Test func preferredBooksComeFirst() async throws {
        let fixture = try LibraryFixture()
        var books: [BookRecord] = []
        for (name, title) in [("x.epub", "甲"), ("y.epub", "乙"), ("z.epub", "丙")] {
            fixture.dates.advance(by: 60)
            let book = try await StyledEPUB.importBook(fixture, named: name, title: title)
            _ = try StyledEPUB.makeOld(fixture, book)
            books.append(book)
        }
        let order = Locked<[String]>([])
        fixture.catalog.onRestyle { order.set(order.value + [$0]) }

        _ = await fixture.library.restyleBooks(preferring: [books[1].id, "not-a-book"], diagnostics: InMemoryDiagnostics())

        #expect(order.value == [books[1].id, books[2].id, books[0].id])
    }

    /// Canceled while on a book: the books before it are restyled, it and the ones after
    /// keep their rows and their old version, and the next run does them.
    @Test func aCanceledRunLeavesEveryBookWhole() async throws {
        let fixture = try LibraryFixture()
        let first = try await StyledEPUB.importBook(fixture, named: "a.epub", title: "甲")
        let second = try await StyledEPUB.importBook(fixture, named: "b.epub", title: "乙")
        let third = try await StyledEPUB.importBook(fixture, named: "c.epub", title: "丙")
        _ = try StyledEPUB.makeOld(fixture, first)
        let oldSecond = try StyledEPUB.makeOld(fixture, second)
        let oldThird = try StyledEPUB.makeOld(fixture, third)
        // Canceled once the second book's chapters are read, before any is converted.
        fixture.catalog.onChapters { bookID in
            if bookID == second.id { cancelCurrentTask() }
        }

        let library = fixture.library
        let summary = await Task {
            await library.restyleBooks(preferring: [first.id, second.id, third.id], diagnostics: InMemoryDiagnostics())
        }.value

        #expect(summary.wasCanceled)
        #expect(summary.books == 1)
        #expect(try fixture.database.books.book(id: first.id)?.styleVersion == BookLibrary.currentStyleVersion)
        for old in [oldSecond, oldThird] {
            #expect(try fixture.database.books.book(id: old.book.id) == old.book)
            #expect(try fixture.database.books.chapters(bookID: old.book.id) == old.chapters)
        }

        fixture.catalog.onChapters(nil)
        let next = await fixture.relaunched().restyleBooks(diagnostics: InMemoryDiagnostics())
        #expect(next.books == 2 && !next.wasCanceled)
    }

    /// A run canceled before it begins changes nothing.
    @Test func aRunCanceledBeforeItBeginsChangesNothing() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let old = try StyledEPUB.makeOld(fixture, book)
        let library = fixture.library
        let summary = await Task {
            cancelCurrentTask()
            return await library.restyleBooks(diagnostics: InMemoryDiagnostics())
        }.value
        #expect(summary.wasCanceled && summary.books == 0)
        #expect(try fixture.database.books.book(id: book.id) == old.book)
        #expect(try fixture.database.books.chapters(bookID: book.id) == old.chapters)
    }

    /// A re-import (or another run) that writes the book while it is converted wins:
    /// nothing of the restyle is written, and it is neither counted nor logged.
    @Test func aBookChangedMeanwhileKeepsWhatChangedIt() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        let old = try StyledEPUB.makeOld(fixture, book)
        let books = fixture.database.books
        fixture.catalog.onChapters { bookID in
            _ = try? books.restyle(bookID: bookID, from: 0, to: BookLibrary.currentStyleVersion, chapters: [])
        }

        let diagnostics = InMemoryDiagnostics()
        let summary = await fixture.library.restyleBooks(diagnostics: diagnostics)

        #expect(summary == BookLibrary.RestyleSummary())
        #expect(diagnostics.events.isEmpty)
        #expect(try fixture.database.books.chapters(bookID: book.id) == old.chapters)
    }

    /// A book deleted while it is converted is not written back.
    @Test func aBookDeletedMeanwhileIsNotWritten() async throws {
        let fixture = try LibraryFixture()
        let book = try await StyledEPUB.importBook(fixture, named: "a.epub")
        _ = try StyledEPUB.makeOld(fixture, book)
        let books = fixture.database.books
        fixture.catalog.onChapters { bookID in try? books.deleteBook(id: bookID) }

        let summary = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        #expect(summary.books == 0 && summary.failedBooks == 0)
        #expect(try fixture.database.books.book(id: book.id) == nil)
    }
}

/// An EPUB with the book's formatting in its chapters (emphasis, strong, an inline color,
/// a centered paragraph), made from `SampleEPUB`, and the rows of a book imported before
/// decision 70.
enum StyledEPUB {
    static let lastNumber = 3
    /// Spine positions of the styled chapters (`SampleEPUB.firstChapterIndex` is chapter 1,
    /// which keeps its picture).
    static let styledIndex = SampleEPUB.firstChapterIndex + 1
    static let lastIndex = SampleEPUB.firstChapterIndex + lastNumber - 1

    static func chapterFile(_ number: Int) -> String {
        "OEBPS/Text/c\(number).xhtml"
    }

    static func body(_ number: Int, changed: Bool = false) -> String {
        """
        <h2>\(SampleEPUB.chapterHeading(number))</h2>
        <p>山路很窄，<em>两旁长满了野草</em>。他背着<strong>竹篓</strong>，一步一步往上走。</p>
        <p style="text-align: center">\(changed ? "天已经全黑了。" : "天色渐渐暗下来。")</p>
        <p>村口的<span style="color: #aa0000">灯</span>一盏一盏亮了。<u>母亲</u>大概又站在门口。</p>
        """
    }

    static func builder(title: String = SampleEPUB.title) -> EPUBArchiveBuilder {
        var builder = SampleEPUB.builder(chapterCount: lastNumber)
        if title != SampleEPUB.title {
            // Another title makes another file: no duplicate.
            builder.add("OEBPS/Text/copyright.xhtml", xhtml("<h2>版权信息</h2><p>\(title)只供测试使用。</p>"))
        }
        for number in 2...lastNumber {
            builder.add(chapterFile(number), xhtml(body(number)))
        }
        return builder
    }

    static func importBook(_ fixture: LibraryFixture, named name: String, title: String = SampleEPUB.title) async throws -> BookRecord {
        try await fixture.importNew(try builder(title: title).write(to: fixture.directory.input.appendingPathComponent(name)))
    }

    /// Rewrites a book's rows as a build before decision 70 left them: version 0, every
    /// run but the headings gone, and the headings too in `strippingHeadingsOf`.
    static func makeOld(
        _ fixture: LibraryFixture, _ book: BookRecord, strippingHeadingsOf headless: Set<Int> = []
    ) throws -> (book: BookRecord, chapters: [ChapterRecord]) {
        var old = book
        old.styleVersion = 0
        let chapters = try fixture.database.books.chapters(bookID: book.id).map { chapter in
            var chapter = chapter
            chapter.styleRuns = headless.contains(chapter.index) ? [] : chapter.styleRuns.filter {
                if case .heading = $0.kind { true } else { false }
            }
            return chapter
        }
        try fixture.database.books.replaceContents(of: old, chapters: chapters)
        return (old, chapters)
    }

    static func texts(_ library: BookLibrary, _ book: BookRecord) async throws -> [String] {
        var texts: [String] = []
        for index in 0..<book.chapterCount {
            texts.append(try await library.displayChapter(bookID: book.id, index: index).text)
        }
        return texts
    }

    /// What points into a book: its positions, a bookmark and an audio piece, made here.
    struct PointingRows: Equatable {
        var positions: BookPositions
        var bookmarks: [Bookmark]
        var piece: PieceRecord?
    }

    static let pieceID = UUID()

    static func rowsPointingInto(_ book: BookRecord, _ database: StorageDatabase) async throws -> PointingRows {
        let chapter = try #require(try database.books.chapter(bookID: book.id, index: styledIndex))
        if try await database.bookmarks.bookmarks(bookID: book.id).isEmpty {
            try await database.positions.save(
                TextPosition(chapterIndex: styledIndex, utf16Offset: 6), kind: .reading, bookID: book.id,
                chapterTextHash: chapter.textHash)
            try await database.positions.save(
                TextPosition(chapterIndex: styledIndex, utf16Offset: 12), kind: .listening, bookID: book.id,
                chapterTextHash: chapter.textHash)
            try await database.bookmarks.save(Bookmark(
                bookID: book.id, position: TextPosition(chapterIndex: styledIndex, utf16Offset: 6),
                chapterTextHash: chapter.textHash, createdAt: LibraryFixture.start))
            let sentence = StoredPiece.SentenceEntry(utf16Range: 0..<9, hash: SentenceHash(ttsText: "山路很窄"))
            try database.audioPieces.insert(PieceRecord(
                piece: StoredPiece(
                    id: pieceID, bookID: book.id, chapterIndex: styledIndex, utf16Range: 0..<9, sentences: [sentence],
                    fingerprint: VoiceFingerprint(
                        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural",
                        outputFormat: "audio-24khz-48kbitrate-mono-mp3"),
                    duration: 0, byteCount: 0, isPinned: false, createdAt: LibraryFixture.start, lastPlayed: nil),
                fileName: "\(book.id)/\(styledIndex)/\(pieceID.uuidString).mp3", state: .partial))
        }
        return PointingRows(
            positions: try await database.positions.positions(bookID: book.id),
            bookmarks: try await database.bookmarks.bookmarks(bookID: book.id),
            piece: try database.audioPieces.record(id: pieceID))
    }
}

/// The owner's test EPUB (576 chapters; skipped when it is not on this machine), restyled
/// after its rows lost their runs: every chapter gets back what the import made, and the
/// time it takes is printed. No text of the book appears here.
@Suite(.serialized) struct RealBookRestyleTests {
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func theTestBookIsRestyledAsImported() async throws {
        let fixture = try LibraryFixture()
        let book = try await fixture.importNew(LocalTestBook.url)
        let imported = try fixture.database.books.chapters(bookID: book.id)
        let old = try StyledEPUB.makeOld(fixture, book)
        let peakBefore = peakResidentBytes()
        let clock = ContinuousClock()
        let start = clock.now

        let summary = await fixture.library.restyleBooks(diagnostics: InMemoryDiagnostics())

        let time = clock.now - start
        #expect(summary.books == 1 && summary.failedBooks == 0 && summary.keptChapters == 0)
        #expect(try fixture.database.books.chapters(bookID: book.id) == imported)
        #expect(try fixture.database.books.book(id: book.id) == book)
        let stripped = imported.filter { $0.styleRuns != old.chapters[$0.index].styleRuns }.count
        print("""
            [RealBook restyle] \(book.chapterCount) chapters, \(summary.chapters) restyled (\(stripped) had lost runs): \
            \(time); process peak RSS before: \(peakBefore >> 20) MB, after: \(peakResidentBytes() >> 20) MB
            """)
    }
}
