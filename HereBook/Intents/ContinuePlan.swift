import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import Storage

/// What "Audiobook Continue" (requests-4 decision 21) plays: the book read or listened to
/// last, with nothing to choose. Pure: the intent hands in the first snapshot of
/// `HereBookServices.positions()`, the books on the shelf and what the coordinator has open.
///
/// - The book: the one whose latest position save (reading or listening) is newest. A
///   position of a book no longer on the shelf is skipped. Ties go to the open book, then
///   to the smaller id, so the choice never depends on dictionary order.
/// - The place: its listening position whenever it has one (`.resume`), wherever it was
///   read since, as every play does (requests-5 decision 39: only 从这里朗读 moves where
///   listening resumes); a book never listened to starts at its reading position
///   (`Start.reading`, decision 38).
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

    /// The listening position whenever the book has one; else the reading position.
    static func start(_ positions: BookPositions) -> Start {
        guard positions.listening == nil, let reading = positions.reading else { return .listening }
        return .reading(reading.position)
    }

    /// Opens if the plan says so, then plays; returns what the play committed to. A reading
    /// position whose chapter is gone (`readingPosition` gives nil) or cannot be read falls
    /// back to the listening position. `retryingRefusal`: as
    /// `PlaybackCoordinator.play(retryingRefusal:)` (`startingAudio`).
    @MainActor
    func run(_ services: HereBookServices, retryingRefusal: Bool = true) async throws(IntentFailure) -> PlayStart {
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
        return try await IntentFailure.command { () async throws(PlaybackError) in
            try await coordinator.play(retryingRefusal: retryingRefusal)
        }
    }
}
