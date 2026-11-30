import BookLibrary
import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ImageIO
import ReaderFonts
import Storage
import Testing
@testable import Listening

/// The reader's side of the facade (PLAN 4.5 "Appearance", 2 Reader: fonts, bookmarks,
/// search): the appearance as one stored value, theme pictures, imported fonts, bookmarks
/// found again by their chapter's text (PLAN 4.1), the search.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ReaderServicesTests {
    // MARK: - Appearance

    @Test func theAppearanceIsStoredAndObserved() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var appearances = rig.services.readerAppearance().makeAsyncIterator()
        #expect(await appearances.next(isolation: #isolation) == ReaderAppearance())

        let mine = ReaderAppearance(theme: .parchment, fontSize: 24, pageTurn: .curl)
        await rig.services.setReaderAppearance(mine)
        #expect(await appearances.next(isolation: #isolation) == mine)

        // The next launch reads it back.
        let next = rig.relaunched()
        try await next.launch()
        var again = next.services.readerAppearance().makeAsyncIterator()
        #expect(await again.next(isolation: #isolation) == mine)
    }

    /// A picture is copied, scaled to a screen, measured; only the one the appearance names
    /// is kept.
    @Test func aThemePictureIsKeptWhileTheAppearanceNamesIt() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let dark = try Self.picture(red: 20, green: 40, blue: 60, side: 3_000)
        let light = try Self.picture(red: 250, green: 240, blue: 200, side: 40)

        let first = try await rig.services.importThemeImage(from: dark)
        #expect(abs(first.averageColor.red - 20.0 / 255) < 0.02)
        #expect(abs(first.averageColor.blue - 60.0 / 255) < 0.02)
        #expect(ReaderTheme.image(first).palette.isDark)
        let firstFile = try #require(rig.services.themeImageURL(first))
        #expect(Self.pixelSize(of: firstFile) == ThemeImageStore.maxPixels)
        await rig.services.setReaderAppearance(ReaderAppearance(theme: .image(first)))

        let second = try await rig.services.importThemeImage(from: light)
        #expect(!ReaderTheme.image(second).palette.isDark)
        // Not saved yet: both are there.
        #expect(rig.themeFiles().count == 2)
        await rig.services.setReaderAppearance(ReaderAppearance(theme: .image(second)))
        #expect(rig.themeFiles() == [second.fileName])
        #expect(rig.services.themeImageURL(first) == nil)
        await rig.services.setReaderAppearance(ReaderAppearance(theme: .black))
        #expect(rig.themeFiles().isEmpty)
    }

    @Test func aFileThatIsNoPictureIsRefused() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("hb-not-a-picture-\(UUID().uuidString).jpg")
        try Data("不是图片".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        await #expect(throws: ThemeImageFailure.notAnImage) { try await rig.services.importThemeImage(from: text) }
        await #expect(throws: ThemeImageFailure.unreadableFile) {
            try await rig.services.importThemeImage(from: text.appendingPathExtension("gone"))
        }
        #expect(rig.themeFiles().isEmpty)
    }

    // MARK: - Fonts

    /// Through the facade: imported, listed after the launch's registration, and removed,
    /// which takes the appearance back to the system font.
    @Test func removingTheFontInUseFallsBackToTheSystemFont() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let picked = FileManager.default.temporaryDirectory.appendingPathComponent("hb-font-\(UUID().uuidString).ttf")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf"), to: picked)
        defer { try? FileManager.default.removeItem(at: picked) }

        #expect(await rig.services.importedFonts().isEmpty)
        let faces = try await rig.services.importFont(from: picked)
        #expect(await rig.services.importedFonts() == faces)
        await rig.services.setReaderAppearance(ReaderAppearance(font: .imported(postScriptName: "Geneva"), fontSize: 26))

        try await rig.services.removeFont(faces[0])
        #expect(await rig.services.importedFonts().isEmpty)
        #expect(try await rig.database.settings.value(for: ReaderSettings.appearance) == ReaderAppearance(fontSize: 26))
    }

    @Test func theFontsOfAnEarlierLaunchAreListed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let picked = FileManager.default.temporaryDirectory.appendingPathComponent("hb-font-\(UUID().uuidString).ttc")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/System/Library/Fonts/Menlo.ttc"), to: picked)
        defer { try? FileManager.default.removeItem(at: picked) }
        let faces = try await rig.services.importFont(from: picked)

        let next = rig.relaunched()
        try await next.launch()
        #expect(Set(await next.services.importedFonts()) == Set(faces))
        try await next.services.removeFont(faces[0])
    }

    // MARK: - Bookmarks

    @Test func aBookmarkIsMadeOnceAtAPlaceAndRemoved() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        var marks = rig.services.bookmarks(bookID: book.id).makeAsyncIterator()
        #expect(await marks.next(isolation: #isolation) == [])

        let place = TextPosition(chapterIndex: 1, utf16Offset: 12)
        let bookmark = try await rig.services.addBookmark(at: place, bookID: book.id)
        #expect(bookmark.position == place)
        #expect(bookmark.chapterTextHash == (try rig.database.books.chapter(bookID: book.id, index: 1))?.textHash)
        #expect(await marks.next(isolation: #isolation) == [bookmark])
        // The same place again: the same bookmark.
        #expect(try await rig.services.addBookmark(at: place, bookID: book.id) == bookmark)
        let earlier = try await rig.services.addBookmark(at: TextPosition(chapterIndex: 0, utf16Offset: 3), bookID: book.id)
        #expect(await marks.next(isolation: #isolation) == [earlier, bookmark])

        await rig.services.removeBookmark(id: bookmark.id)
        #expect(await marks.next(isolation: #isolation) == [earlier])
        await rig.services.removeBookmark(id: bookmark.id)
        await #expect(throws: StorageError.notFound) {
            try await rig.services.addBookmark(at: TextPosition(chapterIndex: 99), bookID: book.id)
        }
        await #expect(throws: StorageError.unknownBook) {
            try await rig.services.addBookmark(at: place, bookID: "nobody")
        }
        // An offset past the chapter's end is its end.
        let length = try #require(try rig.database.books.chapter(bookID: book.id, index: 2)?.utf16Length)
        let end = try await rig.services.addBookmark(at: TextPosition(chapterIndex: 2, utf16Offset: length + 50), bookID: book.id)
        #expect(end.position.utf16Offset == length)
    }

    /// A re-import that puts a chapter in front moves the bookmark with its chapter (the
    /// catalog moves the row); the stream shows it there.
    @Test func bookmarksMoveWithTheirChaptersOnAReimport() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let older = try await rig.services.importBook(from: try BookReplacementTests.file(named: "故乡", TestContent.book)).book
        let bookmark = try await rig.services.addBookmark(at: TextPosition(chapterIndex: 2, utf16Offset: 9), bookID: older.id)
        let withPreface = "序\n" + TestContent.paragraphs[0] + "\n" + TestContent.book
        let newer = try await rig.services.importBook(from: try BookReplacementTests.file(named: "故乡", withPreface)).book
        _ = try await rig.services.replaceBook(id: older.id, withImported: newer)
        await rig.settle()

        let rows = try await rig.database.bookmarks.bookmarks(bookID: older.id)
        #expect(rows.map(\.position) == [TextPosition(chapterIndex: 3, utf16Offset: 9)])
        var marks = rig.services.bookmarks(bookID: older.id).makeAsyncIterator()
        #expect(await marks.next(isolation: #isolation)?.map(\.position) == [TextPosition(chapterIndex: 3, utf16Offset: 9)])
        #expect(rows.first?.id == bookmark.id)
    }

    /// The anchoring of the stream, as `readingPosition`'s: by the chapter's hash.
    @Test func bookmarksAreFoundAgainByTheirChaptersText() {
        let made = Date(timeIntervalSince1970: 1_000)
        func mark(_ chapter: Int, _ offset: Int, _ hash: String, after seconds: TimeInterval = 0) -> Bookmark {
            Bookmark(
                bookID: "b", position: TextPosition(chapterIndex: chapter, utf16Offset: offset), chapterTextHash: hash,
                createdAt: made.addingTimeInterval(seconds))
        }
        let hashes = ["a", "b", "c", "d"]
        let inPlace = mark(1, 5, "b")
        let movedText = mark(0, 7, "c", after: 1)
        let editedChapter = mark(3, 20, "old", after: 2)
        let gone = mark(9, 4, "nowhere", after: 3)
        let anchored = BookmarksFold.anchored([gone, editedChapter, movedText, inPlace], chapterHashes: hashes)
        #expect(anchored.map(\.position) == [
            TextPosition(chapterIndex: 1, utf16Offset: 5), TextPosition(chapterIndex: 2, utf16Offset: 7),
            TextPosition(chapterIndex: 3, utf16Offset: 0),
        ])
        #expect(anchored.map(\.id) == [inPlace.id, movedText.id, editedChapter.id])
        // A text found in two chapters is not a place: its own chapter's start.
        #expect(BookmarksFold.anchored([mark(1, 5, "x")], chapterHashes: ["x", "y", "x"]).map(\.position)
            == [TextPosition(chapterIndex: 1, utf16Offset: 0)])
    }

    // MARK: - Search

    @Test func theSearchIsTheLibrarys() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        let word = String(TestContent.paragraphs[2].prefix(4))
        var hits: [SearchHit] = []
        for try await hit in rig.services.search(bookID: book.id, query: word) { hits.append(hit) }
        // The paragraph is in the book twice.
        #expect(hits.count >= 2)
        #expect(Set(hits.map(\.chapterIndex)).count >= 2)
    }

    // MARK: - Helpers

    /// A PNG of one colour, written to a temporary file.
    static func picture(red: UInt8, green: UInt8, blue: UInt8, side: Int) throws -> URL {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = red
            pixels[index + 1] = green
            pixels[index + 2] = blue
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try pixels.withUnsafeMutableBytes { buffer -> CGImage in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try #require(context.makeImage())
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-theme-\(UUID().uuidString).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    static func pixelSize(of url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        return max(width, height)
    }
}

extension ServicesRig {
    /// The files under Application Support/Themes.
    func themeFiles() -> [String] {
        let themes = directory.appendingPathComponent("Themes")
        return ((try? FileManager.default.contentsOfDirectory(atPath: themes.path)) ?? []).sorted()
    }
}
