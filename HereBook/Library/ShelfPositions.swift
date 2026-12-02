import CoreModel
import Foundation
import Observation
import Storage

/// Each book's progress for the shelf, one observable value per book: the listening
/// position, else the reading position (decision 68: a book with listening progress opens
/// and plays there). The facade's stream changes at every sentence while a book plays; a
/// value is assigned only when it changed, so only the rows whose position moved re-render,
/// not the whole shelf.
@Observable
final class ShelfPositions {
    /// One book's progress.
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
            let progress = Self.progress(saved)
            let mark = mark(for: bookID)
            if mark.position != progress { mark.position = progress }
        }
    }

    /// The listening position, else the reading position (decision 68); nil with neither
    /// ("Not started").
    static func progress(_ positions: BookPositions) -> TextPosition? {
        positions.listening?.position ?? positions.reading?.position
    }
}
