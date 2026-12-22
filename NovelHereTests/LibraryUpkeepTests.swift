import CoreModel
import Foundation
import ListeningContracts
import Observation
import Storage
import Testing
@testable import NovelHere

/// The library's upkeep: a replaced book's cover (app-ui-4), the "Open in" copies left in
/// Documents/Inbox (app-ui-5), and the shelf's progress lines, one per book (app-ui-7).
@MainActor struct LibraryUpkeepTests {
    /// "Replace" keeps the book's id and cover file name but gives it a new import date: the
    /// cover's key changes, so the new cover is decoded instead of the cached old one.
    @Test func aReplacedBooksCoverHasANewKey() {
        let before = CoverThumbnails.Key(bookID: "b", importedAt: Date(timeIntervalSince1970: 100), maxPixels: 90)
        var after = before
        after.importedAt = Date(timeIntervalSince1970: 200)
        #expect(before != after)
        #expect(before.cacheKey != after.cacheKey)
        var otherSize = before
        otherSize.maxPixels = 180
        #expect(before.cacheKey != otherSize.cacheKey)
    }

    /// At launch the Inbox copies no import holds go, except one copied in the last minute
    /// (its hand-over may still come), whatever date the original was last modified: a copy
    /// keeps that date (audit app-downloads-intents-root-bugs#1).
    @Test func strayInboxCopiesAreFoundAndHeldOnesKept() throws {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }
        func file(_ name: String) throws -> URL {
            let url = inbox.appendingPathComponent(name)
            try Data("text".utf8).write(to: url)
            // An original last modified long ago, as a copy keeps it.
            try FileManager.default.setAttributes(
                [.modificationDate: Date.now.addingTimeInterval(-86_400 * 300)], ofItemAtPath: url.path)
            return url
        }
        let killed = try file("killed.txt")
        let held = try file("held.txt")
        let waiting = try file("waiting.epub")
        let now = Date.now
        // All were just copied: none is stray yet.
        #expect(AppModel.strayInboxFiles(in: inbox, keeping: [held, waiting], before: now.addingTimeInterval(-60)).isEmpty)
        // A minute on, the one no import holds is.
        let stray = AppModel.strayInboxFiles(in: inbox, keeping: [held, waiting], before: now.addingTimeInterval(60))
        #expect(stray.map(\.lastPathComponent) == [killed.lastPathComponent])
    }

    /// Loading one book's outline tells only that book's line; the text reads the chapter
    /// and the share of the book.
    @Test func eachBooksOutlineIsObservedAlone() {
        let progress = ShelfProgress()
        let first = progress.outline(for: "a")
        let second = progress.outline(for: "b")
        let changes = ObservationCounter()
        withObservationTracking {
            _ = second.titles
            _ = second.starts
        } onChange: {
            changes.increment()
        }
        progress.store([("一", 50), ("二", 50)], of: "a", importedAt: .now)
        #expect(changes.count == 0)
        #expect(ShelfProgress.text(of: first, at: TextPosition(chapterIndex: 1, utf16Offset: 25)) == "二 · 75%")
        #expect(ShelfProgress.text(of: second, at: TextPosition(chapterIndex: 1, utf16Offset: 0)) == String(localized: "Chapter 2"))
        #expect(ShelfProgress.text(of: first, at: nil) == nil)
        progress.store([("一", 10)], of: "b", importedAt: .now)
        #expect(changes.count == 1)
    }

    /// An untitled chapter is "Part N" as the contents number it (Q7): here the second of
    /// the book's untitled parts, though the third chapter.
    @Test func anUntitledChapterIsNamedAsTheContentsNumberIt() {
        let progress = ShelfProgress()
        let toc = [TOCEntry(title: "", chapterIndex: 0), TOCEntry(title: "序", chapterIndex: 1), TOCEntry(title: "", chapterIndex: 2)]
        progress.store([("", 25), ("序", 25), ("", 50)], toc: toc, of: "a", importedAt: .now)
        let outline = progress.outline(for: "a")
        #expect(ShelfProgress.text(of: outline, at: TextPosition(chapterIndex: 2)) == ChapterLabel.part(2) + " · 50%")
    }

    /// A deleted book's outline is not kept.
    @Test func onlyBooksOnTheShelfAreKept() {
        let progress = ShelfProgress()
        progress.store([("一", 10)], of: "a", importedAt: .now)
        let kept = progress.outline(for: "a")
        progress.store([("一", 10)], of: "b", importedAt: .now)
        progress.keep(only: ["a"])
        #expect(progress.outline(for: "a") === kept)
        #expect(progress.outline(for: "b").titles.isEmpty)
    }

    /// Several files chosen, some of them on the shelf already: the alert at the end names
    /// each such book once, under the failures if any.
    @Test func theImportAlertNamesTheBooksAlreadyOnTheShelf() {
        func book(_ id: String, _ title: String) -> BookRecord {
            BookRecord(
                id: id, metadata: BookMetadata(title: title, author: nil), format: .txt, sourceFileName: "source.txt",
                toc: [], chapterCount: 1, importedAt: Date(timeIntervalSince1970: 0))
        }
        let duplicates = [book("a", "Alpha"), book("b", "Beta"), book("a", "Alpha")]
        let alone = BookImporter.message(failures: [], duplicates: duplicates)
        #expect(alone.components(separatedBy: "Alpha").count == 2)
        #expect(alone.contains("Beta"))

        let failure = BookImporter.Failure(fileName: "x.txt", message: "No text.")
        #expect(BookImporter.message(failures: [failure], duplicates: []) == "No text.")
        let lines = BookImporter.message(failures: [failure], duplicates: duplicates).components(separatedBy: "\n")
        #expect(lines == ["No text.", String(localized: "Already in your library: \(alone)")])
    }
}

/// Decision 68 (default 4): the shelf shows the listening position's progress, else the
/// reading position's; "Not started" with neither.
@MainActor struct ShelfPositionsTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func saved(_ kind: PositionKind, chapter: Int, minutes: Double) -> SavedPosition {
        SavedPosition(
            bookID: "a", kind: kind, position: TextPosition(chapterIndex: chapter), chapterTextHash: "h",
            updatedAt: start.addingTimeInterval(minutes * 60))
    }

    @Test func theListeningPositionElseTheReadingOne() {
        let listening = Self.saved(.listening, chapter: 2, minutes: 1)
        let newerReading = Self.saved(.reading, chapter: 7, minutes: 5)
        #expect(ShelfPositions.progress(BookPositions(reading: newerReading, listening: listening)) == listening.position)
        #expect(ShelfPositions.progress(BookPositions(reading: newerReading)) == newerReading.position)
        #expect(ShelfPositions.progress(BookPositions()) == nil)
    }

    @Test func aStopMovesTheLineToTheReadingPosition() {
        let shelf = ShelfPositions()
        let listening = Self.saved(.listening, chapter: 2, minutes: 1)
        let reading = Self.saved(.reading, chapter: 7, minutes: 5)
        shelf.update(["a": BookPositions(reading: reading, listening: listening)])
        #expect(shelf.mark(for: "a").position == listening.position)
        shelf.update(["a": BookPositions(reading: reading)])
        #expect(shelf.mark(for: "a").position == reading.position)
    }
}

/// Decision 68's two strings are in the catalog with their zh-Hans and a comment.
struct StopStringsTests {
    @Test func stopListeningHasItsChineseAndAComment() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        #expect(bundle.localizedString(forKey: "Stop Listening", value: "\u{0}", table: nil) == "停止朗读")
        #expect(bundle.localizedString(forKey: "Clears this book's listening position.", value: "\u{0}", table: nil)
            == "清除本书的朗读位置。")
        // The source catalog, beside the tests in the repository (the simulator reads the
        // Mac's files).
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NovelHere/Localizable.xcstrings")
        let data = try Data(contentsOf: catalog)
        let strings = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
        for key in ["Stop Listening", "Clears this book's listening position."] {
            let entry = try #require(strings[key] as? [String: Any], "\(key)")
            #expect(!((entry["comment"] as? String) ?? "").isEmpty, "\(key)")
        }
    }
}
