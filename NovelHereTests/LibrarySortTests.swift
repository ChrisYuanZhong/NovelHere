import CoreModel
import Foundation
import ListeningContracts
import SwiftUI
import Testing
@testable import NovelHere

/// The library's orders (`LibrarySort`): Recently Read by each book's latest activity, the
/// default for anyone who has not picked an order, with the other two unchanged.
struct LibrarySortTests {
    private static let day: TimeInterval = 24 * 3600
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func book(_ id: String, title: String, author: String? = nil, importedDay: Double) -> BookRecord {
        BookRecord(
            id: id, metadata: BookMetadata(title: title, author: author), format: .txt, sourceFileName: "source.txt",
            toc: [], chapterCount: 1, importedAt: Self.start.addingTimeInterval(importedDay * Self.day))
    }

    private func date(day: Double) -> Date {
        Self.start.addingTimeInterval(day * Self.day)
    }

    /// Imported a, b, c on days 1, 2, 3: Recently Added lists c, b, a.
    private var shelf: [BookRecord] {
        [
            book("a", title: "Alpha", author: "鲁迅", importedDay: 1),
            book("b", title: "Beta", importedDay: 2),
            book("c", title: "Gamma", importedDay: 3),
        ]
    }

    @Test func recentlyReadPutsTheLatestActivityFirst() {
        // a read on day 5, c listened to on day 4, b only imported (day 2).
        let activity = ["a": date(day: 5), "b": date(day: 2), "c": date(day: 4)]
        let ids = LibrarySort.recentlyRead.arranged(shelf, matching: "", activity: activity).map(\.id)
        #expect(ids == ["a", "c", "b"])
    }

    /// A book the activity does not hold yet (the stream has not caught up with an import)
    /// counts from its import: a book just added comes first.
    @Test func aBookWithoutActivityCountsFromItsImport() {
        let books = shelf + [book("d", title: "Delta", importedDay: 6)]
        let activity = ["a": date(day: 5), "b": date(day: 2), "c": date(day: 4)]
        let ids = LibrarySort.recentlyRead.arranged(books, matching: "", activity: activity).map(\.id)
        #expect(ids == ["d", "a", "c", "b"])
        // With no activity at all, it is the import order.
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "", activity: [:]).map(\.id) == ["c", "b", "a"])
    }

    /// Equal dates go by id, ascending, whatever order the books come in.
    @Test func equalDatesGoById() {
        let same = date(day: 7)
        let activity = ["a": same, "b": same, "c": same]
        let books = [shelf[2], shelf[0], shelf[1]]
        #expect(LibrarySort.recentlyRead.arranged(books, matching: "", activity: activity).map(\.id) == ["a", "b", "c"])
        // A missing date equal to another's import ties the same way.
        let mixed = ["a": date(day: 3)]
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "", activity: mixed).map(\.id) == ["a", "c", "b"])
    }

    /// The query narrows by title or author (ignoring case and width) before ordering.
    @Test func theQueryNarrowsBeforeOrdering() {
        let activity = ["a": date(day: 5), "b": date(day: 9), "c": date(day: 4)]
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: " ga ", activity: activity).map(\.id) == ["c"])
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "鲁迅", activity: activity).map(\.id) == ["a"])
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "TA", activity: activity).map(\.id) == ["b"])
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "a", activity: activity).map(\.id) == ["b", "a", "c"])
        #expect(LibrarySort.recentlyRead.arranged(shelf, matching: "zeta", activity: activity).isEmpty)
    }

    /// The activity changes only Recently Read.
    @Test func theOtherOrdersIgnoreActivity() {
        let activity = ["a": date(day: 9), "b": date(day: 8), "c": date(day: 1)]
        let books = [shelf[1], shelf[2], shelf[0]]
        #expect(LibrarySort.recentlyAdded.arranged(books, matching: "", activity: activity).map(\.id) == ["c", "b", "a"])
        #expect(LibrarySort.title.arranged(books, matching: "", activity: activity).map(\.id) == ["a", "b", "c"])
    }

    /// The sort menu lists the cases in this order.
    @Test func recentlyReadComesFirst() {
        #expect(LibrarySort.allCases == [.recentlyRead, .recentlyAdded, .title])
    }

    /// Stored raw values: an order picked by an earlier build reads back as that order.
    @Test func rawValuesAreStable() {
        #expect(LibrarySort.storageKey == "librarySort")
        #expect(LibrarySort.allCases.map(\.rawValue) == ["recentlyRead", "recentlyAdded", "title"])
    }

    /// The library's `@AppStorage`: Recently Read when nothing is stored (or a value no build
    /// writes), and an order picked before otherwise.
    @Test(arguments: [
        (nil, LibrarySort.recentlyRead), ("recentlyRead", .recentlyRead), ("recentlyAdded", .recentlyAdded),
        ("title", .title), ("continuous", .recentlyRead),
    ] as [(String?, LibrarySort)])
    func theStoredOrderOrTheDefault(stored: String?, shown: LibrarySort) throws {
        let suite = "LibrarySortTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let stored { defaults.set(stored, forKey: LibrarySort.storageKey) }
        let sort = AppStorage(wrappedValue: LibrarySort.initial, LibrarySort.storageKey, store: defaults)
        #expect(sort.wrappedValue == shown)
    }
}
