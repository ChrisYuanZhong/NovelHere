import CoreModel
import Foundation
import Observation
import Testing
@testable import HereBook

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
    /// (its hand-over may still come).
    @Test func strayInboxCopiesAreFoundAndHeldOnesKept() throws {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }
        let now = Date.now
        func file(_ name: String, changed: Date) throws -> URL {
            let url = inbox.appendingPathComponent(name)
            try Data("text".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: url.path)
            return url
        }
        let killed = try file("killed.txt", changed: now.addingTimeInterval(-3_600))
        let held = try file("held.txt", changed: now.addingTimeInterval(-3_600))
        let waiting = try file("waiting.epub", changed: now.addingTimeInterval(-3_600))
        _ = try file("just-copied.txt", changed: now)
        let stray = AppModel.strayInboxFiles(in: inbox, keeping: [held, waiting], before: now.addingTimeInterval(-60))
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
}
