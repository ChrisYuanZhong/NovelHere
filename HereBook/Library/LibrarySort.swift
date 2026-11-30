import CoreModel
import Foundation
import ListeningContracts

/// The library's three orders (PLAN 2 "sort", PLAN 10 "Library sort"): Recently Read, the
/// default, by each book's latest activity (the latest of its import and the saves of its
/// reading and listening positions, so a book just added comes first, as Recent does in
/// Apple Books); Recently Added, newest import first; and Title.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recentlyRead
    case recentlyAdded
    case title

    /// Where the picked order is kept (`@AppStorage`): an order picked before stays picked,
    /// as its raw value is stored.
    static let storageKey = "librarySort"
    /// The order for anyone who has not picked one.
    static let initial = LibrarySort.recentlyRead

    var id: Self { self }

    var label: String {
        switch self {
        case .recentlyRead: String(localized: "Recently Read", comment: "Library sort order: the book read or listened to last first (最近阅读).")
        case .recentlyAdded: String(localized: "Recently Added")
        case .title: String(localized: "Title")
        }
    }

    /// The books in this order, narrowed to those whose title or author holds `query`
    /// (ignoring case and width, as the system's own search does). `activity` is each book's
    /// latest activity by id (`AppModel.latestActivity`); a book it does not hold yet (just
    /// imported, before the stream's next value) counts from its import.
    func arranged(_ books: [BookRecord], matching query: String, activity: [String: Date]) -> [BookRecord] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty
            ? books
            : books.filter { book in
                book.metadata.title.localizedStandardContains(query)
                    || (book.metadata.author?.localizedStandardContains(query) ?? false)
            }
        switch self {
        case .recentlyRead:
            // Equal dates by id, as the facade orders them, so the shelf does not reshuffle.
            return matching
                .map { (book: $0, date: activity[$0.id] ?? $0.importedAt) }
                .sorted { $0.date != $1.date ? $0.date > $1.date : $0.book.id < $1.book.id }
                .map(\.book)
        case .recentlyAdded:
            return matching.sorted { $0.importedAt > $1.importedAt }
        case .title:
            return matching.sorted { $0.metadata.title.localizedStandardCompare($1.metadata.title) == .orderedAscending }
        }
    }
}
