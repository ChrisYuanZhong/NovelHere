import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ReaderFonts
import Storage

// The reader's settings and tools (PLAN 4.5 "Appearance", 2 Reader: fonts, bookmarks,
// in-book search; 10 sheets: reader appearance, TOC / bookmarks / search).
extension NovelHereServices {
    // MARK: - Appearance

    /// The reader's appearance: now and after every change. The first call of this launch
    /// (or of `userThemes()`) starts the reconcile of the themes (`reconcileThemes`).
    public func readerAppearance() -> AsyncStream<ReaderAppearance> {
        startThemeReconcile()
        return storage.lasting { [settings = database.settings] in settings.observe(ReaderSettings.appearance) }
    }

    /// The reader's appearance as stored now, read once (`readerAppearance()` without
    /// following it); nil when it can't be read.
    public func currentReaderAppearance() async -> ReaderAppearance? {
        try? await database.settings.value(for: ReaderSettings.appearance)
    }

    /// Saves the appearance; the pictures no theme, no draft and the appearance name are
    /// removed (design-2 §4.3). A write that fails is recorded in the diagnostics log, and
    /// the stream keeps the stored value. Returns whether it was saved.
    @discardableResult
    public func setReaderAppearance(_ appearance: ReaderAppearance) async -> Bool {
        do throws(StorageError) {
            try await database.settings.set(appearance, for: ReaderSettings.appearance)
        } catch {
            database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            return false
        }
        for picture in appearance.themes.userThemes.compactMap(\.picture) { themeImages.state.release(picture.fileName) }
        await removeUnusedThemeImages()
        return true
    }

    /// Copies a picture into Application Support/Themes for a theme's page (scaled down
    /// until its longer side is at most `maxPixels`, the longer side of the screen the app
    /// is on; nil keeps its size), with its average color. The picture is held, so no cleanup
    /// removes it, until a theme or the appearance that names it is saved (`saveUserTheme`,
    /// `setReaderAppearance`) or it is let go (`releaseThemeImage`, a discarded draft). A
    /// picture still held when the app ends goes at the next launch.
    public func importThemeImage(from url: URL, maxPixels: Int?) async throws(ThemeImageFailure) -> ThemeImage {
        try await themeImages.importImage(from: url, maxPixels: maxPixels)
    }

    /// The file of a theme picture, for the reader to draw; nil when it is gone.
    public nonisolated func themeImageURL(_ image: ThemeImage) -> URL? {
        themeImages.url(of: image)
    }

    // MARK: - Fonts

    /// Every imported face, once the launch's registration has run (a face listed here can
    /// be found by its PostScript name).
    public func importedFonts() async -> [ImportedFont] {
        _ = await fontRegistration.value
        return await fonts.fonts()
    }

    /// Copies a TTF / OTF / TTC / OTC file into Application Support/Fonts, checks it with
    /// CoreText and registers it for the process; returns its faces.
    public func importFont(from url: URL) async throws(FontImportFailure) -> [ImportedFont] {
        _ = await fontRegistration.value
        return try await fonts.importFont(from: url)
    }

    /// Unregisters and deletes the file that holds `font` (a collection's other faces go
    /// with it). An appearance set in one of them goes back to the system font.
    public func removeFont(_ font: ImportedFont) async throws(FontImportFailure) {
        _ = await fontRegistration.value
        let removed = Set(try await fonts.remove(font).map(\.postScriptName))
        guard let appearance = try? await database.settings.value(for: ReaderSettings.appearance) else { return }
        let fallen = appearance.withoutFonts(removed)
        if fallen != appearance { await setReaderAppearance(fallen) }
    }

    // MARK: - Search

    /// `BookLibrary.search`: the book's display text, chapter by chapter, off the main actor.
    /// The one place of this object that hands out SHOWN offsets (decision 121): a hit's
    /// range is in the text as shown under the book's text replacements when the search ran,
    /// for marking in the chapter the reader displays. It is not kept and not handed back:
    /// after a `BookTextChange.textChanged` for the book the search is run again.
    public nonisolated func search(bookID: String, query: String) -> AsyncThrowingStream<SearchHit, Error> {
        library.search(bookID: bookID, query: query)
    }

    // MARK: - Bookmarks

    /// A book's bookmarks in reading order, now and after every change to them or to its
    /// chapters, each found again the way `readingPosition` is (PLAN 4.1): in its chapter
    /// while that has the text it was made in; else in the one chapter that has that text
    /// now, at the same offset; else at the start of its chapter, whose text changed. A
    /// bookmark whose chapter is gone and whose text is nowhere is left out (its row stays).
    ///
    /// Each position is a stored one (decision 121), and the list does not change with the
    /// book's text replacements: the reader converts a bookmark with the map of the chapter
    /// it shows it in, and tells whether the page holds one by the page's stored range.
    public func bookmarks(bookID: String) -> AsyncStream<[Bookmark]> {
        let repositories = (bookmarks: database.bookmarks, books: database.books)
        let marks = storage.lasting { repositories.bookmarks.observe(bookID: bookID) }
        let hashes = storage.lasting { repositories.books.observeChapterHashes(bookID: bookID) }
        return CombinedStream.make(
            BookmarksFold(),
            sources: [
                { update in
                    for await list in marks { update { $0.bookmarks = list } }
                },
                { update in
                    for await list in hashes { update { $0.chapterHashes = list } }
                },
            ],
            output: { $0.output })
    }

    /// Bookmarks the place, with its chapter's text hash. `position` is a stored position
    /// (decision 121), kept within the chapter's stored length, and the bookmark returned
    /// has it. A bookmark at that very place is returned as it is, not made twice. Throws `.unknownBook` for a book that is not in the
    /// library, `.notFound` for a chapter it does not have; any other failure is also
    /// recorded in the diagnostics log (PLAN 11), as a failed removal is.
    public func addBookmark(at position: TextPosition, bookID: String) async throws(StorageError) -> Bookmark {
        do throws(StorageError) {
            return try await Self.addBookmark(
                at: position, bookID: bookID, database: database, now: environment.dates.now())
        } catch {
            if error != .unknownBook, error != .notFound {
                database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            }
            throw error
        }
    }

    /// Removes the bookmark; one that is not there is not an error. A write that fails is
    /// recorded in the diagnostics log, and the bookmark stays in the stream.
    public func removeBookmark(id: UUID) async {
        do throws(StorageError) {
            try await database.bookmarks.remove(id: id)
        } catch {
            database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
        }
    }

    /// Off the main actor: the chapter row is read for its hash.
    @concurrent
    nonisolated static func addBookmark(
        at position: TextPosition, bookID: String, database: StorageDatabase, now: Date
    ) async throws(StorageError) -> Bookmark {
        guard let chapter = try database.books.chapter(bookID: bookID, index: position.chapterIndex) else {
            throw try database.books.book(id: bookID) == nil ? .unknownBook : .notFound
        }
        let place = TextPosition(
            chapterIndex: position.chapterIndex, utf16Offset: min(max(position.utf16Offset, 0), chapter.utf16Length))
        let existing = { () async throws(StorageError) -> Bookmark? in
            try await database.bookmarks.bookmarks(bookID: bookID).first { $0.position == place }
        }
        if let bookmark = try await existing() { return bookmark }
        let bookmark = Bookmark(bookID: bookID, position: place, chapterTextHash: chapter.textHash, createdAt: now)
        do throws(StorageError) {
            try await database.bookmarks.save(bookmark)
        } catch .duplicate {
            // Made at the same place meanwhile.
            if let other = try await existing() { return other }
            throw .duplicate
        }
        return bookmark
    }
}

/// What `bookmarks(bookID:)` has received: the rows and the chapters' text hashes.
struct BookmarksFold: Sendable {
    var bookmarks: [Bookmark]?
    var chapterHashes: [String]?

    var output: [Bookmark]? {
        guard let bookmarks, let chapterHashes else { return nil }
        return Self.anchored(bookmarks, chapterHashes: chapterHashes)
    }

    /// Each bookmark where its text is now (see `NovelHereServices.bookmarks`), in reading
    /// order; one with nowhere to go is left out.
    static func anchored(_ bookmarks: [Bookmark], chapterHashes: [String]) -> [Bookmark] {
        let indicesByHash = Dictionary(grouping: chapterHashes.indices, by: { chapterHashes[$0] })
        return bookmarks.compactMap { bookmark -> Bookmark? in
            var moved = bookmark
            let index = bookmark.position.chapterIndex
            let indexHolds = chapterHashes.indices.contains(index)
            if indexHolds, chapterHashes[index] == bookmark.chapterTextHash { return bookmark }
            if let same = indicesByHash[bookmark.chapterTextHash], same.count == 1 {
                moved.position.chapterIndex = same[0]
                return moved
            }
            guard indexHolds else { return nil }
            moved.position.utf16Offset = 0
            return moved
        }
        .sorted { ($0.position, $0.createdAt) < ($1.position, $1.createdAt) }
    }
}
