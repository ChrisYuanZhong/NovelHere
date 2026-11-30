import CoreModel
import Foundation
import Observation
import Storage

/// Each book's latest position for the shelf, one observable value per book (the newer of
/// its stored reading and listening positions). The facade's stream changes at every
/// sentence while a book plays; a value is assigned only when it changed, so only the rows
/// whose position moved re-render, not the whole shelf.
@Observable
final class ShelfPositions {
    /// One book's latest position.
    @Observable
    final class Mark {
        fileprivate(set) var position: TextPosition?
    }

    @ObservationIgnored private var marks: [String: Mark] = [:]

    /// The book's mark; nil position while it has none stored.
    func mark(for bookID: String) -> Mark {
        if let mark = marks[bookID] { return mark }
        let mark = Mark()
        marks[bookID] = mark
        return mark
    }

    /// Takes the stream's positions; a book that has none any more (deleted) goes back to nil.
    func update(_ positions: [String: BookPositions]) {
        for (bookID, mark) in marks where positions[bookID] == nil && mark.position != nil {
            mark.position = nil
        }
        for (bookID, saved) in positions {
            let latest = Self.latest(saved)
            let mark = mark(for: bookID)
            if mark.position != latest { mark.position = latest }
        }
    }

    /// The position the user moved last, reading or listening.
    private static func latest(_ positions: BookPositions) -> TextPosition? {
        [positions.reading, positions.listening].compactMap(\.self).max { $0.updatedAt < $1.updatedAt }?.position
    }
}
