import CoreModel
import Foundation
import ListeningContracts

/// The library's two orders (PLAN 2 "sort"): newest import first, as the facade lists the
/// books, or by title.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recentlyAdded
    case title

    var id: Self { self }

    var label: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently Added")
        case .title: String(localized: "Title")
        }
    }

    /// The books in this order, narrowed to those whose title or author holds `query`
    /// (ignoring case and width, as the system's own search does).
    func arranged(_ books: [BookRecord], matching query: String) -> [BookRecord] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty
            ? books
            : books.filter { book in
                book.metadata.title.localizedStandardContains(query)
                    || (book.metadata.author?.localizedStandardContains(query) ?? false)
            }
        switch self {
        case .recentlyAdded:
            return matching.sorted { $0.importedAt > $1.importedAt }
        case .title:
            return matching.sorted { $0.metadata.title.localizedStandardCompare($1.metadata.title) == .orderedAscending }
        }
    }
}
