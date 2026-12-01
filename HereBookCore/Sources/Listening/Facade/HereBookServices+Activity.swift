import Foundation
import ListeningContracts
import Storage

// The library's Recently Read order (PLAN 10, the owner's decision of 2026-11-29): books by
// their latest activity, the last time each was read or listened to, or its import when
// that is later, so a book just added comes first (as Recent does in Apple Books).
extension HereBookServices {
    /// Every book's latest activity by book id: the latest of its `importedAt`, its reading
    /// position's `updatedAt` and its listening position's `updatedAt`.
    ///
    /// Yielded when the shelf's order by these dates changes (newest first, ties by id
    /// ascending), or a book is added or removed; not at every save of a position. Reading
    /// or listening to the book that is first already yields nothing, though its listening
    /// position is saved at every sentence: the dates yielded last are kept while the order
    /// stands, so a date may be older than the latest save while its book's rank holds.
    /// Opening another book (its first settle saves the reading position) or playing
    /// another (its first sentence saves the listening position) moves it first and yields.
    public func latestActivity() -> AsyncStream<[String: Date]> {
        let books = storage.lasting { [books = database.books] in books.observeBooks() }
        let reading = readingPositionRows.subscribe()
        let listening = listeningPositionRows.subscribe()
        return CombinedStream.make(
            LatestActivityFold(),
            sources: [
                { update in
                    for await rows in books {
                        update {
                            $0.books = rows
                            $0.refresh()
                        }
                    }
                },
                { update in
                    for await rows in reading {
                        update {
                            $0.reading = rows
                            $0.refresh()
                        }
                    }
                },
                { update in
                    for await rows in listening {
                        update {
                            $0.listening = rows
                            $0.refresh()
                        }
                    }
                },
            ],
            output: { $0.shown })
    }
}

/// The rows `latestActivity()` has received, and the dates it shows.
struct LatestActivityFold: Sendable {
    var books: [BookRecord]?
    var reading: [SavedPosition]?
    var listening: [SavedPosition]?
    /// What the stream yields; nil until every source has delivered.
    private(set) var shown: [String: Date]?
    /// `shown`'s order, kept so that each refresh sorts the books once.
    private var shownOrder: [String] = []

    /// Takes the dates the rows give now when they order the books otherwise than `shown`
    /// does, or are of other books; else keeps `shown`, so an equal output is not yielded.
    mutating func refresh() {
        guard let books, let reading, let listening else { return }
        let fresh = Self.latest(books: books, reading: reading, listening: listening)
        let order = Self.order(fresh)
        if shown != nil, order == shownOrder { return }
        shown = fresh
        shownOrder = order
    }

    /// The latest of each book's import and its positions' saves. A position of a book that
    /// is not in `books` (deleted meanwhile) is left out.
    static func latest(books: [BookRecord], reading: [SavedPosition], listening: [SavedPosition]) -> [String: Date] {
        var dates = Dictionary(books.map { ($0.id, $0.importedAt) }, uniquingKeysWith: max)
        for position in reading + listening {
            guard let date = dates[position.bookID], position.updatedAt > date else { continue }
            dates[position.bookID] = position.updatedAt
        }
        return dates
    }

    /// Book ids, the newest date first; equal dates by id, ascending.
    static func order(_ dates: [String: Date]) -> [String] {
        dates.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }
}
