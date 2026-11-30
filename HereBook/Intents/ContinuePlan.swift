import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import Storage

/// What "Audiobook Continue" (requests-4 decision 21) plays: the book read or listened to
/// last, from the later of its two places (PLAN 6.11 keeps them apart), with nothing to
/// choose. Pure: the intent hands in the first snapshot of `HereBookServices.positions()`,
/// the books on the shelf and what the coordinator has open.
///
/// - The book: the one whose latest position save (reading or listening) is newest. A
///   position of a book no longer on the shelf is skipped. Ties go to the open book, then
///   to the smaller id, so the choice never depends on dictionary order.
/// - The place: the listening position (`.resume`), or the reading position when it was
///   saved later and is somewhere else (`Start.reading`), so a book only read, or read on
///   past where listening stopped, starts where the reader is.
/// - No positions at all: the open book, where it is. No book at all: `.noBookOpen`.
/// - While audio plays, nothing moves: "continue" keeps playing what plays.
nonisolated struct ContinuePlan: Equatable {
    /// Where the chosen book starts.
    enum Start: Equatable {
        /// The stored listening position (`OpenPosition.resume`).
        case listening
        /// The reading position, resolved when the plan runs (`HereBookServices
        /// .readingPosition`, which follows a re-import); the stored one is kept here for
        /// the tests and the log.
        case reading(TextPosition)
    }

    struct Opening: Equatable {
        var bookID: String
        var start: Start
    }

    /// How far a reading position may lie before the listening position in the same chapter
    /// and still count as the same place, in UTF-16 units: the reader saves the top of the
    /// page or screen that shows the sentence being read (it follows playback, and saves
    /// again when the app goes to the background or the reader closes), which is up to a
    /// screen of text earlier. Three thousand is more than a page holds at the smallest
    /// type. A reading position further back, in another chapter, or ahead of the listening
    /// position is a place the listener moved to.
    static let samePlaceWindow = 3_000

    /// The book that plays.
    var bookID: String
    /// The book to open first, and where; nil plays the open book from where it is.
    var opening: Opening?

    /// - Parameters:
    ///   - openBookID: the book open in the coordinator, if any.
    ///   - isPlaying: audio is heard now (`AppModel.isAudible`).
    ///   - positions: every book's positions, as stored (`HereBookServices.positions()`).
    ///   - books: the ids of the books on the shelf.
    /// - Throws: `.playback(.noBookOpen)` when no book has a position and none is open.
    init(
        openBookID: String?, isPlaying: Bool, positions: [String: BookPositions], books: Set<String>
    ) throws(IntentFailure) {
        if isPlaying, let openBookID {
            bookID = openBookID
            opening = nil
            return
        }
        let candidates = positions.compactMap { id, positions -> (id: String, positions: BookPositions, latest: Date)? in
            guard books.contains(id), let latest = Self.latestSave(positions) else { return nil }
            return (id, positions, latest)
        }
        let newest = candidates.max { lhs, rhs in
            if lhs.latest != rhs.latest { return lhs.latest < rhs.latest }
            if (lhs.id == openBookID) != (rhs.id == openBookID) { return rhs.id == openBookID }
            return lhs.id > rhs.id
        }
        guard let newest else {
            guard let openBookID else { throw .playback(.noBookOpen) }
            bookID = openBookID
            opening = nil
            return
        }
        bookID = newest.id
        let start = Self.start(newest.positions)
        opening = newest.id == openBookID && start == .listening ? nil : Opening(bookID: newest.id, start: start)
    }

    /// The later of a book's two saves; nil when it has neither.
    static func latestSave(_ positions: BookPositions) -> Date? {
        [positions.reading?.updatedAt, positions.listening?.updatedAt].compactMap(\.self).max()
    }

    /// The reading position when it was saved after the listening position and is not the
    /// place listening stopped at (`samePlaceWindow`); else the listening position.
    static func start(_ positions: BookPositions) -> Start {
        guard let reading = positions.reading else { return .listening }
        guard let listening = positions.listening else { return .reading(reading.position) }
        guard reading.updatedAt > listening.updatedAt,
            !isSamePlace(reading: reading.position, listening: listening.position)
        else { return .listening }
        return .reading(reading.position)
    }

    /// The reader shows where listening stopped: the same chapter, not past the listening
    /// position, and at most `samePlaceWindow` before it.
    static func isSamePlace(reading: TextPosition, listening: TextPosition) -> Bool {
        guard reading.chapterIndex == listening.chapterIndex else { return false }
        let behind = listening.utf16Offset - reading.utf16Offset
        return (0...samePlaceWindow).contains(behind)
    }

    /// Opens if the plan says so, then plays; returns what the play committed to. A reading
    /// position whose chapter is gone (`readingPosition` gives nil) or cannot be read falls
    /// back to the listening position.
    @MainActor
    func run(_ services: HereBookServices) async throws(IntentFailure) -> PlayStart {
        let coordinator = services.coordinator
        if let opening {
            let position: OpenPosition
            switch opening.start {
            case .listening:
                position = .resume
            case .reading:
                if let place = try? await services.readingPosition(bookID: opening.bookID) {
                    position = .text(place)
                } else {
                    position = .resume
                }
            }
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await coordinator.open(bookID: opening.bookID, at: position)
            }
        }
        return try await IntentFailure.command { () async throws(PlaybackError) in try await coordinator.play() }
    }
}
